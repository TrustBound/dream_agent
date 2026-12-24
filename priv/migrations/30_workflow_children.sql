--- migration:up
-- Keep the binding to a particular child even when the input and output
-- bodies have been removed. The parent owns the group and slot records.
CREATE TABLE agent_workflow_children (
  organization text NOT NULL,
  parent_id uuid NOT NULL,
  parent_session uuid NOT NULL,
  group_sequence bigint NOT NULL,
  slot_sequence bigint NOT NULL,
  child_id uuid NOT NULL,
  PRIMARY KEY (organization,child_id),
  UNIQUE (organization,parent_session,slot_sequence),
  FOREIGN KEY (organization,child_id,parent_id)
    REFERENCES agent_runs(organization,id,parent_run_id),
  FOREIGN KEY (organization,parent_session,group_sequence,parent_id)
    REFERENCES agent_steps(organization,session_id,sequence,run_id),
  FOREIGN KEY (organization,parent_session,slot_sequence,parent_id)
    REFERENCES agent_steps(organization,session_id,sequence,run_id)
);
CREATE INDEX agent_workflow_group ON agent_workflow_children(organization,parent_session,group_sequence);
ALTER TABLE agent_workflow_children ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_workflow_children FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_workflow_children
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );
CREATE TRIGGER agent_keep_workflow_children
BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_workflow_children
FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- The trusted adapter verifies the entire pinned Plan, including the
-- selected input and child registration, before calling this function.
-- Use plan_to_key and invocation_to_key verbatim. Commit before dispatch.
CREATE FUNCTION agent_start_workflow_child(
  tenant text, parent_key uuid, worker uuid, claim bigint,
  expected_version uuid, group_key text, slot_key text, child agent_helper_start
) RETURNS agent_steps LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  parent agent_runs;
  batch agent_steps;
  slot agent_steps;
BEGIN
  parent := agent_lock_worker(tenant,parent_key,worker,claim);
  SELECT * INTO batch FROM agent_steps
    WHERE organization=tenant AND run_id=parent.id AND session_id=parent.session_id
      AND definition_version=parent.definition_version AND workflow_key=group_key
      AND kind='workflow_step' AND state='started' AND payload_ref IS NOT NULL
      AND start_transaction IS DISTINCT FROM pg_current_xact_id() FOR UPDATE;
  IF NOT FOUND OR slot_key IS NULL OR child.input_ref IS NULL THEN
    RAISE EXCEPTION 'Workflow plan unavailable' USING ERRCODE='55000';
  END IF;
  slot := agent_start_step(tenant,parent.id,worker,claim,'workflow_step',NULL,slot_key,child.input_ref,'{}');
  PERFORM agent_start_helper(tenant,parent.id,worker,claim,expected_version,child);
  INSERT INTO agent_workflow_children(organization,parent_id,parent_session,group_sequence,slot_sequence,child_id)
    VALUES(tenant,parent.id,parent.session_id,batch.sequence,slot.sequence,child.id);
  RETURN slot;
END
$body$;

-- Capture only the linked child's committed terminal result. Preserve its
-- reference for typed restoration and any associated audit and wake-ups.
CREATE FUNCTION agent_finish_workflow_child(
  tenant text, parent_key uuid, worker uuid, claim bigint, expected_version uuid,
  group_key text, slot_key text, child_key uuid, child_version uuid, result_sequence bigint,
  facts agent_audit_fact[], events agent_feed_fact[], targets agent_work_target[]
) RETURNS agent_steps LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  parent agent_runs;
  position_key bigint;
  result_body uuid;
BEGIN
  parent := agent_lock_worker(tenant,parent_key,worker,claim);
  SELECT w.slot_sequence,r.result_ref INTO position_key,result_body
    FROM agent_workflow_children w
    JOIN agent_steps g ON (g.organization,g.session_id,g.sequence)=(w.organization,w.parent_session,w.group_sequence)
    JOIN agent_steps s ON (s.organization,s.session_id,s.sequence)=(w.organization,w.parent_session,w.slot_sequence)
    JOIN agent_runs c ON (c.organization,c.id)=(w.organization,w.child_id)
    JOIN agent_steps r ON (r.organization,r.session_id,r.run_id)=(c.organization,c.session_id,c.id)
    WHERE w.organization=tenant AND w.parent_id=parent.id AND w.child_id=child_key
      AND parent.run_version=expected_version AND c.root_run_id=parent.root_run_id
      AND g.workflow_key=group_key AND g.definition_version=parent.definition_version AND g.state='started'
      AND s.workflow_key=slot_key AND s.definition_version=parent.definition_version AND s.state='started'
      AND c.status='finished' AND c.run_version=child_version AND r.definition_version=c.definition_version
      AND r.sequence=result_sequence AND r.kind='run_finished' AND r.state='finished'
      AND r.result_ref IS NOT NULL FOR SHARE OF c;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Workflow result unavailable' USING ERRCODE='55000';
  END IF;
  RETURN agent_finish_step(tenant,parent_key,worker,claim,position_key,result_body,'{}',facts,events,targets);
END
$body$;

UPDATE agent_schema_version SET version = 30;

--- migration:down
DROP FUNCTION agent_finish_workflow_child(text,uuid,uuid,bigint,uuid,text,text,uuid,uuid,bigint,
  agent_audit_fact[],agent_feed_fact[],agent_work_target[]);
DROP FUNCTION agent_start_workflow_child(text,uuid,uuid,bigint,uuid,text,text,agent_helper_start);
DROP TABLE agent_workflow_children;
UPDATE agent_schema_version SET version = 29;

--- migration:end
