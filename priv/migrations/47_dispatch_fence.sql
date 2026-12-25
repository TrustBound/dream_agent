--- migration:up
-- Historical dispatches retain their original action identity. Never infer
-- their worker from the server that happens to own the tree during upgrade.
ALTER TABLE agent_tool_dispatches ADD COLUMN owner_id uuid, ADD COLUMN generation bigint;

CREATE FUNCTION agent_check_dispatch_claim() RETURNS trigger LANGUAGE plpgsql AS $body$
BEGIN
  PERFORM agent_lock_worker(NEW.organization,NEW.run_id,NEW.owner_id,NEW.generation);
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_dispatch_claim AFTER INSERT ON agent_tool_dispatches
  FOR EACH ROW EXECUTE FUNCTION agent_check_dispatch_claim();

-- The trusted writer holds the current authorization and budget evidence
-- through commit. A worker generation never replaces the action reference.
CREATE FUNCTION agent_start_dispatch(
  tenant text, member uuid, worker uuid, claim bigint, expected_version uuid,
  action_key uuid, action_revision uuid, details uuid, provider_call text
) RETURNS agent_steps LANGUAGE plpgsql AS $body$
DECLARE
  selected agent_runs;
  started agent_steps;
BEGIN
  selected := agent_lock_worker(tenant,member,worker,claim);
  IF selected.status <> 'running' OR selected.run_version IS DISTINCT FROM expected_version
     OR NOT EXISTS(SELECT FROM agent_action_revisions a WHERE a.organization=tenant
       AND a.action_ref=action_key AND a.revision=action_revision AND a.details_ref=details) THEN
    RAISE EXCEPTION 'Dispatch does not match the current run and action' USING ERRCODE='55000';
  END IF;
  started := agent_start_step(tenant,member,worker,claim,'tool_call',provider_call,NULL,details,'{}');
  INSERT INTO agent_tool_dispatches
    (organization,run_id,session_id,sequence,action_ref,revision,owner_id,generation)
    VALUES(tenant,member,started.session_id,started.sequence,action_key,action_revision,worker,claim);
  RETURN started;
END
$body$;

CREATE OR REPLACE FUNCTION agent_start_helper(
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
  -- Revalidate after child journal writes, including any lock wait.
  PERFORM agent_lock_worker(tenant,parent_key,worker,claim);
  RETURN started;
END
$body$;

UPDATE agent_schema_version SET version = 47;

--- migration:down
CREATE OR REPLACE FUNCTION agent_start_helper(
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
DROP FUNCTION agent_start_dispatch(text,uuid,uuid,bigint,uuid,uuid,uuid,uuid,text);
DROP TRIGGER agent_dispatch_claim ON agent_tool_dispatches;
DROP FUNCTION agent_check_dispatch_claim();
ALTER TABLE agent_tool_dispatches DROP COLUMN owner_id, DROP COLUMN generation;
UPDATE agent_schema_version SET version = 46;

--- migration:end
