--- migration:up
-- Only a trusted transaction adapter constructs this proof. Lock current
-- authority and check the pinned review, rejection and round policy first.
CREATE TYPE agent_review_target AS (
  organization text, parent_id uuid, writer_id uuid, writer_session uuid,
  writer_agent uuid, writer_definition text, draft_ref uuid, reviewer_id uuid,
  review_key text, verdict_ref uuid, source_ref uuid
);
CREATE TYPE agent_review_grant AS (
  checked_in xid8, permitted boolean, authority_ref uuid, approved agent_review_target
);

-- Store references only. Recheck content availability and permissions
-- on consumption rather than copying the draft or verdict into the queue.
CREATE TABLE agent_review_feedback (
  organization text NOT NULL,
  parent_id uuid NOT NULL,
  writer_id uuid NOT NULL,
  writer_session uuid NOT NULL,
  reviewer_id uuid NOT NULL,
  source_ref uuid NOT NULL,
  accepted_position bigint NOT NULL,
  authority_ref uuid NOT NULL,
  PRIMARY KEY (organization,reviewer_id),
  FOREIGN KEY (organization,writer_id) REFERENCES agent_workflow_children(organization,child_id),
  FOREIGN KEY (organization,reviewer_id) REFERENCES agent_workflow_children(organization,child_id),
  FOREIGN KEY (organization,writer_id,writer_session) REFERENCES agent_runs(organization,id,session_id),
  FOREIGN KEY (organization,writer_session,accepted_position) REFERENCES agent_session_inputs,
  FOREIGN KEY (organization,writer_session,source_ref,reviewer_id)
    REFERENCES agent_session_inputs(organization,session_id,source_ref,source_item)
);
ALTER TABLE agent_review_feedback ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_review_feedback FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_review_feedback
  USING (organization=NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime'));
CREATE TRIGGER agent_preserve_review_feedback
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_review_feedback
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

CREATE FUNCTION agent_accept_review_feedback(
  target agent_review_target, worker uuid, claim bigint, expected_version uuid,
  basis agent_review_grant
) RETURNS agent_review_feedback LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  parent agent_runs;
  saved agent_review_feedback;
  accepted agent_session_inputs;
BEGIN
  IF basis.checked_in IS DISTINCT FROM pg_current_xact_id() OR basis.permitted IS NOT TRUE
     OR basis.authority_ref IS NULL OR basis.approved IS DISTINCT FROM target
     OR target IS NOT DISTINCT FROM NULL OR target.source_ref IS NULL THEN
    RAISE EXCEPTION 'Missing current review authority' USING ERRCODE='42501';
  END IF;
  parent := agent_lock_worker(target.organization,target.parent_id,worker,claim);
  IF parent.run_version IS DISTINCT FROM expected_version OR parent.status <> 'running' THEN
    RAISE EXCEPTION 'Review parent changed' USING ERRCODE='55000';
  END IF;

  PERFORM FROM agent_workflow_children w
    JOIN agent_runs writer ON (writer.organization,writer.id)=(w.organization,w.child_id)
    JOIN agent_steps draft ON (draft.organization,draft.session_id,draft.sequence)=
      (w.organization,w.parent_session,w.slot_sequence)
    JOIN agent_workflow_children r ON (r.organization,r.parent_id,r.parent_session)=
      (w.organization,w.parent_id,w.parent_session)
    JOIN agent_runs reviewer ON (reviewer.organization,reviewer.id)=(r.organization,r.child_id)
    JOIN agent_steps verdict ON (verdict.organization,verdict.session_id,verdict.sequence)=
      (r.organization,r.parent_session,r.slot_sequence)
    JOIN agent_steps review ON (review.organization,review.session_id,review.sequence)=
      (r.organization,r.parent_session,r.group_sequence)
    WHERE (w.organization,w.parent_id,w.parent_session,w.child_id,r.child_id)=
      (parent.organization,parent.id,parent.session_id,target.writer_id,target.reviewer_id)
      AND (writer.session_id,writer.agent_ref,writer.definition_version)=
          (target.writer_session,target.writer_agent,target.writer_definition)
      AND writer.root_run_id=parent.root_run_id AND reviewer.root_run_id=parent.root_run_id
      AND writer.status='finished' AND reviewer.status='finished'
      AND w.slot_sequence<r.group_sequence AND review.workflow_key=target.review_key
      AND review.definition_version=parent.definition_version
      AND draft.definition_version=parent.definition_version
      AND verdict.definition_version=parent.definition_version
      AND draft.state='finished' AND verdict.state='finished'
      AND draft.result_ref=target.draft_ref AND verdict.result_ref=target.verdict_ref
    FOR UPDATE OF writer,reviewer,draft,verdict,review;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Review evidence changed or missing' USING ERRCODE='55000';
  END IF;

  SELECT * INTO saved FROM agent_review_feedback f
    WHERE (f.organization,f.reviewer_id)=(parent.organization,target.reviewer_id);
  IF FOUND THEN
    IF (saved.parent_id,saved.writer_id,saved.writer_session,saved.source_ref)
       IS DISTINCT FROM (parent.id,target.writer_id,target.writer_session,target.source_ref) THEN
      RAISE EXCEPTION 'Review destination changed' USING ERRCODE='55000';
    END IF;
  ELSE
    PERFORM agent_order_delivery(parent.organization,target.writer_session,target.source_ref,target.reviewer_id);
    SELECT * INTO STRICT accepted FROM agent_session_inputs i
      WHERE (i.organization,i.session_id,i.source_ref,i.source_item)=
        (parent.organization,target.writer_session,target.source_ref,target.reviewer_id);
    INSERT INTO agent_review_feedback VALUES(parent.organization,parent.id,target.writer_id,
      target.writer_session,target.reviewer_id,target.source_ref,accepted.accepted_position,basis.authority_ref)
      RETURNING * INTO STRICT saved;
  END IF;
  PERFORM agent_lock_worker(parent.organization,parent.id,worker,claim);
  RETURN saved;
END
$body$;
UPDATE agent_schema_version SET version = 54;

--- migration:down
DROP FUNCTION agent_accept_review_feedback(agent_review_target,uuid,bigint,uuid,agent_review_grant);
DROP TABLE agent_review_feedback;
DROP TYPE agent_review_grant;
DROP TYPE agent_review_target;
UPDATE agent_schema_version SET version = 53;

--- migration:end
