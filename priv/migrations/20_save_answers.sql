--- migration:up
-- Never infer which answer or authority was submitted from the decision's
-- later state. Retain the requested version and disposition even for refusals.
ALTER TABLE agent_decision_records
  ADD COLUMN requested_outcome text,
  ADD COLUMN requested_action_ref uuid,
  ADD COLUMN requested_revision uuid,
  ADD COLUMN authority_ref uuid,
  ADD COLUMN refusal text;

CREATE TYPE agent_reviewed_answer AS (
  decision_id uuid, reviewed_version uuid, action_ref uuid, revision uuid,
  disposition text, answer_ref uuid, reason_ref uuid
);

-- The authenticated path of the respondent is independent of the path
-- of the agent that originally raised the question.
CREATE TYPE agent_respondent AS (
  organization text, submitter text, authority_agent_ref uuid, agent_refs uuid[]
);

-- Only a trusted adapter constructs this result from its current,
-- transactionally protected authority source. Never decode it from a client.
CREATE TYPE agent_answer_authority AS (
  checked_in xid8, respondent agent_respondent, roles text[], authority_ref uuid,
  effective_version uuid, request agent_reviewed_answer,
  review_policy_ref text, review_policy_version text, review_evidence_ref uuid,
  policy_result text, verdict text
);

-- Inbound answers have no worker claim. Serialize with changes to the
-- originating run before locking the decision. Lock again on save.
CREATE FUNCTION agent_lock_decision(tenant text, decision_key uuid)
RETURNS agent_decisions LANGUAGE plpgsql AS $body$
DECLARE
  member uuid;
  current_row agent_decisions;
BEGIN
  SELECT r.id INTO member FROM agent_runs r
    JOIN agent_decisions d ON (r.organization,r.id)=(d.organization,d.run_id)
    WHERE d.organization=tenant AND d.id=decision_key FOR UPDATE OF r;
  SELECT * INTO current_row FROM agent_decisions d
    WHERE d.organization=tenant AND d.id=decision_key AND d.run_id=member FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No decision in this scope' USING ERRCODE='no_data_found';
  END IF;
  RETURN current_row;
END
$body$;

-- The adapter checks AnswerDecision and any applicable ApproveAction
-- permission under this transaction's authority locks. Check that the
-- result still belongs to this caller, decision, proposal and answer.
CREATE FUNCTION agent_answer_refusal(
  pending agent_decisions, caller agent_respondent, submitted agent_reviewed_answer, basis agent_answer_authority
) RETURNS text LANGUAGE plpgsql AS $body$
BEGIN
  IF caller.organization IS DISTINCT FROM pending.organization
     OR basis.respondent IS DISTINCT FROM caller OR caller.submitter IS NULL
     OR basis.checked_in IS DISTINCT FROM pg_current_xact_id()
     OR basis.authority_ref IS NULL OR basis.request IS DISTINCT FROM submitted THEN
    RETURN 'authority_unavailable';
  END IF;
  IF pending.status='closed' THEN RETURN 'closed'; END IF;
  IF basis.effective_version IS DISTINCT FROM pending.version
     OR submitted.reviewed_version IS NULL
     OR (submitted.action_ref,submitted.revision) IS DISTINCT FROM (pending.action_ref,pending.revision)
     OR (basis.review_policy_ref,basis.review_policy_version) IS DISTINCT FROM
        (pending.review_policy_ref,pending.review_policy_version) THEN
    RETURN 'changed';
  END IF;
  IF pending.assigned_to IS NOT NULL AND pending.assigned_to<>caller.submitter THEN
    RETURN 'not_assignee';
  END IF;
  IF pending.answered_by_role IS NOT NULL AND
     (pending.answered_by_role=ANY(basis.roles)) IS NOT TRUE THEN
    RETURN 'role_missing';
  END IF;
  IF basis.verdict IS NULL OR basis.verdict NOT IN ('allow','allow_prior_view') THEN
    RETURN 'authority_refused';
  END IF;
  IF submitted.reviewed_version<>pending.version AND
     (basis.verdict<>'allow_prior_view' OR NOT EXISTS (
       SELECT FROM agent_decision_records r
        WHERE r.organization=pending.organization AND r.decision_id=pending.id
          AND r.effective_version=submitted.reviewed_version AND r.action_snapshot_recorded
          AND (r.effective_action_ref,r.effective_revision) IS NOT DISTINCT FROM
              (pending.action_ref,pending.revision))) THEN
    RETURN 'changed';
  END IF;
  IF (CASE submitted.disposition
        WHEN 'answered' THEN pending.kind='question' AND submitted.answer_ref IS NOT NULL
        WHEN 'approved' THEN pending.kind IN ('approval','plan') AND
          (pending.kind='plan' OR pending.action_ref IS NOT NULL)
        WHEN 'denied' THEN pending.kind IN ('approval','plan')
        ELSE false END) IS NOT TRUE THEN
    RETURN 'invalid_answer';
  END IF;
  IF pending.review_policy_ref IS NOT NULL THEN
    IF basis.policy_result IS DISTINCT FROM
        (CASE submitted.disposition WHEN 'denied' THEN 'review_denied' ELSE 'review_satisfied' END) THEN
      RETURN 'review_unresolved';
    END IF;
    IF NOT EXISTS (
      SELECT FROM agent_review_evidence e WHERE e.organization=pending.organization
        AND e.id=basis.review_evidence_ref AND e.decision_id=pending.id
        AND e.reviewed_version=submitted.reviewed_version
        AND (e.review_policy_ref,e.review_policy_version)=(pending.review_policy_ref,pending.review_policy_version)
        AND (e.action_ref,e.revision) IS NOT DISTINCT FROM (pending.action_ref,pending.revision)
    ) THEN RETURN 'evidence_mismatch'; END IF;
  ELSIF basis.review_evidence_ref IS NOT NULL OR basis.policy_result IS NOT NULL THEN
    RETURN 'evidence_mismatch';
  END IF;
  RETURN NULL;
END
$body$;

-- An answer is an inbound fact. It never completes the worker's pending
-- journal step or dispatches the action. A committed wake targets this run.
CREATE FUNCTION agent_save_answer(
  caller agent_respondent, submitted agent_reviewed_answer,
  basis agent_answer_authority, event_key uuid, feed_key uuid
) RETURNS agent_decision_records LANGUAGE plpgsql AS $body$
DECLARE
  tenant text := caller.organization;
  pending agent_decisions;
  fact agent_decision_records;
  rejected text;
  observed timestamptz;
  next_position bigint;
  origin_session uuid;
  origin_step bigint;
  origin_feed uuid;
BEGIN
  pending := agent_lock_decision(tenant,submitted.decision_id);
  rejected := agent_answer_refusal(pending,caller,submitted,basis);
  observed := clock_timestamp();
  SELECT coalesce(max(position),0)+1 INTO next_position FROM agent_decision_records
    WHERE organization=tenant AND decision_id=pending.id;
  INSERT INTO agent_decision_records(organization,id,decision_id,action,actor,review_policy_ref,
      review_policy_version,review_evidence_ref,detail_ref,reviewed_version,effective_version,
      position,at,requested_outcome,requested_action_ref,requested_revision,authority_ref,refusal)
    VALUES(tenant,event_key,pending.id,CASE WHEN rejected IS NULL THEN 'closed' ELSE 'refused' END,
      caller.submitter,pending.review_policy_ref,pending.review_policy_version,
      CASE WHEN rejected IS NULL THEN basis.review_evidence_ref END,
      CASE WHEN rejected IS NULL THEN coalesce(submitted.reason_ref,submitted.answer_ref) END,
      submitted.reviewed_version,pending.version,next_position,observed,
      submitted.disposition,submitted.action_ref,submitted.revision,
      CASE WHEN rejected IS DISTINCT FROM 'authority_unavailable' THEN basis.authority_ref END,rejected)
    RETURNING * INTO fact;
  INSERT INTO agent_audit(organization,id,run_id,actor,authority_agent_ref,agent_refs,event,target,outcome,detail_ref,at)
    VALUES(tenant,event_key,pending.run_id,caller.submitter,caller.authority_agent_ref,caller.agent_refs,'decision.'||fact.action,
      pending.id::text,coalesce(rejected,submitted.disposition),fact.authority_ref,observed);
  IF rejected IS NOT NULL THEN RETURN fact; END IF;

  UPDATE agent_decisions SET status='closed',outcome=submitted.disposition,closed_by=caller.submitter,
    answer_ref=submitted.answer_ref,reason_ref=submitted.reason_ref,closed_at=observed
    WHERE organization=tenant AND id=pending.id AND status='open' AND version=pending.version;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Decision changed before saving' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;

  -- A legacy decision may have no recorded opening step. Preserve the
  -- missing position and use only a feed that belongs to this run tree.
  SELECT r.session_id,h.opened_step,e.feed_id INTO STRICT origin_session,origin_step,origin_feed
    FROM agent_runs r
    LEFT JOIN agent_decision_records h ON h.organization=r.organization
      AND h.decision_id=pending.id AND h.action='opened' AND h.opened_run_id=r.id
    LEFT JOIN agent_feed_entries e ON e.organization=r.organization AND e.event_id=h.id
    WHERE r.organization=tenant AND r.id=pending.run_id;
  PERFORM 1 FROM agent_feeds WHERE organization=tenant AND id=feed_key
    AND root_run_id=pending.root_run_id AND (origin_feed IS NULL OR origin_feed=feed_key) FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No matching decision feed' USING ERRCODE='foreign_key_violation';
  END IF;
  SELECT coalesce(max(position),0)+1 INTO next_position FROM agent_feed_entries
    WHERE organization=tenant AND feed_id=feed_key;
  INSERT INTO agent_feed_entries(organization,feed_id,position,event_id,root_run_id,
      run_id,session_id,step_sequence,event,visibility,provenance_ref,at)
    VALUES(tenant,feed_key,next_position,event_key,pending.root_run_id,pending.run_id,
      origin_session,origin_step,'decision.closed','public',pending.id,observed);
  PERFORM agent_enqueue_wakeup(tenant,
    ROW(event_key,pending.run_id,'decision.closed')::agent_work_target,pending.root_run_id,observed);
  RETURN fact;
END
$body$;

UPDATE agent_schema_version SET version = 20;

--- migration:down
DROP FUNCTION agent_save_answer(agent_respondent,agent_reviewed_answer,agent_answer_authority,uuid,uuid);
DROP FUNCTION agent_answer_refusal(agent_decisions,agent_respondent,agent_reviewed_answer,agent_answer_authority);
DROP FUNCTION agent_lock_decision(text,uuid);
DROP TYPE agent_answer_authority,agent_respondent,agent_reviewed_answer;
ALTER TABLE agent_decision_records
  DROP COLUMN refusal,
  DROP COLUMN authority_ref,
  DROP COLUMN requested_revision,
  DROP COLUMN requested_action_ref,
  DROP COLUMN requested_outcome;
UPDATE agent_schema_version SET version = 19;

--- migration:end
