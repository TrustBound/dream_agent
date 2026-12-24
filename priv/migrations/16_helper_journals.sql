--- migration:up
-- A child is a separate run and session on its parent's ownership tree.
-- Keep the link on each parent step without putting an ID into a tool-call
-- or workflow key. The journal still uses separate start and finish commits.
ALTER TABLE agent_runs
  ADD CONSTRAINT agent_helper_parent_key UNIQUE (organization,id,parent_run_id);
CREATE TABLE agent_helper_steps (
  organization text NOT NULL,
  child_id uuid NOT NULL,
  parent_id uuid NOT NULL,
  parent_session uuid NOT NULL,
  parent_sequence bigint NOT NULL,
  kind text NOT NULL CHECK (kind IN ('agent_spawned','agent_report')),
  PRIMARY KEY (organization,child_id,kind),
  UNIQUE (organization,parent_session,parent_sequence),
  FOREIGN KEY (organization,child_id,parent_id)
    REFERENCES agent_runs(organization,id,parent_run_id),
  FOREIGN KEY (organization,parent_session,parent_sequence,parent_id)
    REFERENCES agent_steps(organization,session_id,sequence,run_id)
);
ALTER TABLE agent_helper_steps ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_helper_steps FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_helper_steps
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );
CREATE TRIGGER agent_keep_helper_steps
BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_helper_steps
FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- Hold the tree lock from agent_lock_worker through admission and commit.
-- Use the root's resolved shape even if this worker is several levels down.
CREATE FUNCTION agent_check_tree_capacity(
  tenant text, tree uuid, proposed_depth integer, entering uuid
) RETURNS void LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  shape jsonb;
  counting text;
  occupied bigint;
BEGIN
  -- A lock alone does not invalidate an older repeatable-read snapshot.
  -- Write the tree row on each admission while preserving the lease generation.
  UPDATE agent_run_trees t SET generation=t.generation FROM agent_runs r
    WHERE (r.organization,r.id)=(t.organization,t.root_run_id)
      AND t.organization=tenant AND t.root_run_id=tree
    RETURNING r.limits INTO STRICT shape;
  counting := coalesce(shape->>'agent_counting','count_unfinished');
  IF counting NOT IN ('count_unfinished','count_executing')
     OR jsonb_typeof(shape->'depth') IS DISTINCT FROM 'number'
     OR jsonb_typeof(shape->'concurrent_agents') IS DISTINCT FROM 'number' THEN
    RAISE EXCEPTION 'Resolve the root shape before admitting a helper' USING ERRCODE='invalid_parameter_value';
  END IF;
  IF proposed_depth > (shape->>'depth')::numeric THEN
    RAISE EXCEPTION 'DepthLimit' USING ERRCODE='check_violation';
  END IF;
  SELECT count(*) INTO occupied FROM agent_runs r
    WHERE r.organization=tenant AND r.root_run_id=tree
      AND r.id IS DISTINCT FROM entering
      AND CASE counting WHEN 'count_unfinished' THEN r.status <> 'finished'
                        ELSE r.status = 'running' END;
  IF occupied >= (shape->>'concurrent_agents')::numeric THEN
    RAISE EXCEPTION 'AgentLimit' USING ERRCODE='check_violation';
  END IF;
END
$body$;

-- An execution-only tree releases capacity on parking. Re-entering a
-- running state must contend for capacity under the same tree lock.
CREATE FUNCTION agent_resume_member(
  tenant text, member uuid, worker uuid, claim bigint,
  expected_version uuid, next_version uuid
) RETURNS agent_runs LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  selected agent_runs;
BEGIN
  selected := agent_lock_worker(tenant,member,worker,claim);
  IF selected.run_version IS DISTINCT FROM expected_version OR selected.status NOT IN ('ready','waiting') THEN
    RAISE EXCEPTION 'Member changed' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  PERFORM agent_check_tree_capacity(tenant,selected.root_run_id,selected.depth,member);
  PERFORM agent_lock_worker(tenant,member,worker,claim);
  UPDATE agent_runs SET status='running',run_version=next_version
    WHERE organization=tenant AND id=member RETURNING * INTO STRICT selected;
  RETURN selected;
END
$body$;

CREATE TYPE agent_helper_start AS (
  id uuid, session_id uuid, run_version uuid, agent_ref uuid, agent_name text,
  definition_version text, input_order text, input_ref uuid
);

-- The adapter verifies the registered binding, caller, effective budget and
-- mode in this transaction. The child inherits its tree from the locked parent.
CREATE FUNCTION agent_start_helper(
  tenant text, parent_key uuid, worker uuid, claim bigint,
  expected_version uuid, child agent_helper_start
) RETURNS agent_steps LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  parent agent_runs;
  started agent_steps;
BEGIN
  parent := agent_lock_worker(tenant,parent_key,worker,claim);
  IF parent.run_version IS DISTINCT FROM expected_version OR parent.status <> 'running' THEN
    RAISE EXCEPTION 'Parent changed' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  PERFORM agent_check_tree_capacity(tenant,parent.root_run_id,parent.depth+1,NULL);
  INSERT INTO agent_sessions(organization,id,created_by,input_order)
    VALUES(tenant,child.session_id,parent.started_by,child.input_order);
  INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,parent_run_id,depth,agent_path,agent_refs,status,
    started_by,started_by_roles,limits,mode,driver)
  VALUES(tenant,child.id,child.session_id,child.agent_ref,child.agent_name,child.definition_version,
    child.run_version,parent.root_run_id,parent.id,parent.depth+1,
    parent.agent_path || '/' || child.agent_name,array_append(parent.agent_refs,child.agent_ref),
    'running',parent.started_by,parent.started_by_roles,parent.limits,parent.mode,parent.driver);
  started := agent_start_step(tenant,parent.id,worker,claim,'agent_spawned',NULL,NULL,child.input_ref,'{}');
  INSERT INTO agent_helper_steps(organization,child_id,parent_id,parent_session,parent_sequence,kind)
    VALUES(tenant,child.id,parent.id,started.session_id,started.sequence,started.kind);
  PERFORM agent_start_step(tenant,child.id,worker,claim,'user_message',NULL,NULL,child.input_ref,'{}');
  RETURN started;
END
$body$;

-- Deliver a committed final result to the immediate parent only. Visibility
-- checks on the referenced payload remain the adapter's responsibility.
CREATE FUNCTION agent_start_helper_report(
  tenant text, parent_key uuid, worker uuid, claim bigint, child_key uuid,
  expected_version uuid, result_sequence bigint
) RETURNS agent_steps LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  parent agent_runs;
  result_body uuid;
  report agent_steps;
BEGIN
  parent := agent_lock_worker(tenant,parent_key,worker,claim);
  SELECT s.result_ref INTO result_body FROM agent_runs r JOIN agent_steps s
    ON (s.organization,s.run_id,s.session_id)=(r.organization,r.id,r.session_id)
    JOIN agent_helper_steps h ON (h.organization,h.child_id,h.kind)=(r.organization,r.id,'agent_spawned')
    WHERE r.organization=tenant AND r.id=child_key AND r.parent_run_id=parent.id
      AND r.root_run_id=parent.root_run_id AND r.run_version=expected_version AND r.status='finished'
      AND s.kind='run_finished' AND s.sequence=result_sequence AND s.state='finished'
      AND s.result_ref IS NOT NULL AND s.definition_version=r.definition_version FOR SHARE OF r;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No matching finished helper' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  report := agent_start_step(tenant,parent.id,worker,claim,'agent_report',NULL,NULL,result_body,'{}');
  INSERT INTO agent_helper_steps(organization,child_id,parent_id,parent_session,parent_sequence,kind)
    VALUES(tenant,child_key,parent.id,report.session_id,report.sequence,report.kind);
  RETURN report;
END
$body$;

UPDATE agent_schema_version SET version = 16;

--- migration:down
DROP FUNCTION agent_start_helper_report(text,uuid,uuid,bigint,uuid,uuid,bigint);
DROP FUNCTION agent_start_helper(text,uuid,uuid,bigint,uuid,agent_helper_start);
DROP TYPE agent_helper_start;
DROP FUNCTION agent_resume_member(text,uuid,uuid,bigint,uuid,uuid);
DROP FUNCTION agent_check_tree_capacity(text,uuid,integer,uuid);
DROP TABLE agent_helper_steps;
ALTER TABLE agent_runs DROP CONSTRAINT agent_helper_parent_key;
UPDATE agent_schema_version SET version = 15;

--- migration:end
