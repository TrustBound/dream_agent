--- migration:up
-- The trusted adapter verifies the pinned workflow, input, current audience,
-- writer eligibility and round policy under lock before constructing a grant.
CREATE TYPE agent_revision_target AS (
  feedback agent_review_target, group_key text, slot_key text, plan_ref uuid,
  child_id uuid, child_version uuid
);
CREATE TYPE agent_revision_grant AS (
  checked_in xid8, permitted boolean, authority_ref uuid, approved agent_revision_target
);
CREATE TABLE agent_writer_revisions (
  organization text NOT NULL,
  reviewer_id uuid NOT NULL,
  child_id uuid NOT NULL,
  initial_version uuid NOT NULL,
  authority_ref uuid NOT NULL,
  PRIMARY KEY (organization, reviewer_id),
  UNIQUE (organization, child_id),
  FOREIGN KEY (organization, reviewer_id) REFERENCES agent_review_feedback,
  FOREIGN KEY (organization, child_id) REFERENCES agent_workflow_children(organization,child_id)
);
ALTER TABLE agent_writer_revisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_writer_revisions FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_writer_revisions
  USING (organization=NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime'));
CREATE TRIGGER agent_preserve_writer_revision
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_writer_revisions
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

CREATE FUNCTION agent_start_writer_revision(
  target agent_revision_target, worker uuid, claim bigint, expected_version uuid,
  basis agent_revision_grant
) RETURNS agent_writer_revisions LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  request agent_review_target := target.feedback;
  parent agent_runs;
  writer agent_runs;
  saved agent_writer_revisions;
  receipt agent_review_feedback;
  batch agent_steps;
  slot agent_steps;
  spawned agent_steps;
  ordering text;
BEGIN
  IF basis.checked_in IS DISTINCT FROM pg_current_xact_id() OR basis.permitted IS NOT TRUE
     OR basis.authority_ref IS NULL OR basis.approved IS DISTINCT FROM target
     OR target IS NOT DISTINCT FROM NULL OR request IS NOT DISTINCT FROM NULL THEN
    RAISE EXCEPTION 'Missing revision authority' USING ERRCODE='42501';
  END IF;
  parent := agent_lock_worker(request.organization,request.parent_id,worker,claim);
  IF NOT EXISTS (SELECT FROM agent_review_feedback f
      WHERE (f.organization,f.reviewer_id)=(parent.organization,request.reviewer_id)) THEN
    RAISE EXCEPTION 'Feedback was not admitted' USING ERRCODE='55000';
  END IF;
  -- Revalidate both terminal slots and the pinned writer without admitting new input.
  receipt := agent_accept_review_feedback(request,worker,claim,expected_version,
    ROW(basis.checked_in,basis.permitted,basis.authority_ref,request)::agent_review_grant);
  SELECT * INTO batch FROM agent_steps
    WHERE organization=parent.organization AND run_id=parent.id AND session_id=parent.session_id
      AND definition_version=parent.definition_version AND workflow_key=target.group_key
      AND kind='workflow_step' AND payload_ref=target.plan_ref
      AND start_transaction IS DISTINCT FROM pg_current_xact_id() FOR UPDATE;
  IF NOT FOUND OR target.slot_key IS NULL OR target.child_id IS NULL OR target.child_version IS NULL THEN
    RAISE EXCEPTION 'Revision plan unavailable' USING ERRCODE='55000';
  END IF;
  SELECT * INTO saved FROM agent_writer_revisions r
    WHERE (r.organization,r.reviewer_id)=(parent.organization,receipt.reviewer_id);
  IF FOUND THEN
    IF (saved.child_id,saved.initial_version) IS DISTINCT FROM (target.child_id,target.child_version)
       OR NOT EXISTS (SELECT FROM agent_workflow_children c JOIN agent_steps s
           ON (s.organization,s.session_id,s.sequence)=(c.organization,c.parent_session,c.slot_sequence)
         WHERE (c.organization,c.child_id,c.parent_id,c.group_sequence)=
           (parent.organization,saved.child_id,parent.id,batch.sequence)
           AND s.workflow_key=target.slot_key AND s.payload_ref=request.verdict_ref) THEN
      RAISE EXCEPTION 'Revision changed' USING ERRCODE='55000';
    END IF;
    PERFORM agent_lock_worker(parent.organization,parent.id,worker,claim);
    RETURN saved;
  END IF;
  SELECT input_order INTO STRICT ordering FROM agent_sessions
    WHERE organization=parent.organization AND id=receipt.writer_session FOR UPDATE;
  IF batch.state <> 'started' OR EXISTS (
      SELECT FROM agent_input_processing p WHERE (p.organization,p.session_id,p.accepted_position)=
        (parent.organization,receipt.writer_session,receipt.accepted_position)
    ) OR EXISTS (
      SELECT FROM agent_session_inputs i
      WHERE i.organization=parent.organization AND i.session_id=receipt.writer_session
        AND i.accepted_position<receipt.accepted_position
        AND (ordering='shared' OR i.source_ref=receipt.source_ref)
        AND NOT EXISTS (SELECT FROM agent_input_processing p
          WHERE (p.organization,p.session_id,p.accepted_position)=
                (i.organization,i.session_id,i.accepted_position))
    ) THEN
    RAISE EXCEPTION 'Revision input is not eligible' USING ERRCODE='55000';
  END IF;
  SELECT * INTO STRICT writer FROM agent_runs WHERE organization=parent.organization AND id=receipt.writer_id;
  PERFORM agent_check_tree_capacity(parent.organization,parent.root_run_id,parent.depth+1,NULL);
  PERFORM agent_record_processing(parent.organization,receipt.writer_session,receipt.accepted_position,'started');
  slot := agent_start_step(parent.organization,parent.id,worker,claim,'workflow_step',NULL,
    target.slot_key,request.verdict_ref,'{}');
  INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,parent_run_id,depth,agent_path,agent_refs,status,
    started_by,started_by_roles,limits,mode,driver)
  VALUES(parent.organization,target.child_id,writer.session_id,writer.agent_ref,writer.agent_name,
    writer.definition_version,target.child_version,parent.root_run_id,parent.id,parent.depth+1,
    writer.agent_path,writer.agent_refs,'running',parent.started_by,parent.started_by_roles,
    parent.limits,parent.mode,parent.driver);
  spawned := agent_start_step(parent.organization,parent.id,worker,claim,'agent_spawned',NULL,NULL,request.verdict_ref,'{}');
  INSERT INTO agent_helper_steps(organization,child_id,parent_id,parent_session,parent_sequence,kind)
    VALUES(parent.organization,target.child_id,parent.id,spawned.session_id,spawned.sequence,spawned.kind);
  PERFORM agent_start_step(parent.organization,target.child_id,worker,claim,'user_message',NULL,NULL,request.verdict_ref,'{}');
  INSERT INTO agent_workflow_children(organization,parent_id,parent_session,group_sequence,slot_sequence,child_id)
    VALUES(parent.organization,parent.id,parent.session_id,batch.sequence,slot.sequence,target.child_id);
  INSERT INTO agent_writer_revisions VALUES(parent.organization,receipt.reviewer_id,target.child_id,
    target.child_version,basis.authority_ref) RETURNING * INTO STRICT saved;
  PERFORM agent_lock_worker(parent.organization,parent.id,worker,claim);
  RETURN saved;
END
$body$;
UPDATE agent_schema_version SET version = 55;

--- migration:down
DROP FUNCTION agent_start_writer_revision(agent_revision_target,uuid,bigint,uuid,agent_revision_grant);
DROP TABLE agent_writer_revisions;
DROP TYPE agent_revision_grant;
DROP TYPE agent_revision_target;
UPDATE agent_schema_version SET version = 54;

--- migration:end
