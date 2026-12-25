--- migration:up
-- Store the origin of the fresh check separately from the worker verdict.
-- A historical approval cannot stand in for a live review at dispatch.
CREATE TABLE agent_dispatch_reviews (
  organization text NOT NULL,
  attempt_id uuid NOT NULL,
  decision_id uuid NOT NULL,
  position bigint NOT NULL,
  review_evidence_ref uuid NOT NULL,
  authority_ref uuid NOT NULL,
  checked_in xid8 NOT NULL,
  PRIMARY KEY(organization,attempt_id,decision_id,position),
  FOREIGN KEY(organization,attempt_id,decision_id,position)
    REFERENCES agent_dispatch_approvals DEFERRABLE INITIALLY DEFERRED,
  FOREIGN KEY(organization,review_evidence_ref) REFERENCES agent_review_evidence
);
ALTER TABLE agent_dispatch_reviews ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_dispatch_reviews FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_dispatch_reviews USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_keep_dispatch_review BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_dispatch_reviews FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

CREATE FUNCTION agent_require_dispatch_review() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  receipt agent_decision_records;
BEGIN
  SELECT * INTO STRICT receipt FROM agent_decision_records
    WHERE (organization,decision_id,position)=(NEW.organization,NEW.decision_id,NEW.position);
  IF receipt.review_policy_ref IS NOT NULL AND NOT EXISTS (
    SELECT FROM agent_dispatch_reviews v WHERE (v.organization,v.attempt_id,v.decision_id,v.position)
      =(NEW.organization,NEW.attempt_id,NEW.decision_id,NEW.position)
      AND v.checked_in=pg_current_xact_id() AND v.review_evidence_ref=receipt.review_evidence_ref
  ) THEN
    RAISE EXCEPTION 'Current policy check required' USING ERRCODE='55000';
  END IF;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_review_before_dispatch BEFORE INSERT ON agent_dispatch_approvals
  FOR EACH ROW EXECUTE FUNCTION agent_require_dispatch_review();

-- The application verifies each attributable requirement under its authority
-- lock. Recheck the original submitter and delegation separately from the
-- runtime permission held by the actor about to perform the operation.
CREATE FUNCTION agent_start_policy_attempt(request agent_approved_dispatch,
    proof agent_dispatch_authority, review agent_answer_authority)
RETURNS agent_action_attempts LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  current_decision agent_decisions;
  receipt agent_decision_records;
  reviewer agent_respondent := review.respondent;
  answer agent_reviewed_answer := review.request;
BEGIN
  PERFORM agent_lock_worker(request.tenant,request.member,request.worker,request.claim);
  current_decision := agent_lock_decision(request.tenant,request.decision_key);
  SELECT r.* INTO receipt FROM agent_decision_records r
    JOIN agent_audit a ON (a.organization,a.id)=(r.organization,r.id)
    JOIN agent_review_evidence e ON (e.organization,e.id)=(r.organization,r.review_evidence_ref)
    WHERE r.organization=request.tenant AND r.id=request.approval_key AND r.decision_id=request.decision_key
      AND r.action='closed' AND r.requested_outcome='approved' AND r.refusal IS NULL
      AND r.actor=reviewer.submitter AND a.actor=r.actor AND a.event='decision.closed'
      AND a.authority_agent_ref IS NOT DISTINCT FROM reviewer.authority_agent_ref
      AND a.agent_refs=reviewer.agent_refs AND reviewer.organization=r.organization
      AND (r.review_policy_ref,r.review_policy_version,r.effective_version)
        =(current_decision.review_policy_ref,current_decision.review_policy_version,current_decision.version)
      AND (review.review_policy_ref,review.review_policy_version,review.effective_version)
        =(r.review_policy_ref,r.review_policy_version,r.effective_version)
      AND (e.decision_id,e.reviewed_version,e.review_policy_ref,e.review_policy_version,e.action_ref,e.revision)
        =(r.decision_id,r.reviewed_version,r.review_policy_ref,r.review_policy_version,r.effective_action_ref,r.effective_revision)
      AND (answer.decision_id,answer.reviewed_version,answer.action_ref,answer.revision,answer.disposition)
        =(r.decision_id,r.reviewed_version,r.effective_action_ref,r.effective_revision,r.requested_outcome)
      AND review.review_evidence_ref=e.id AND review.checked_in=pg_current_xact_id()
      AND review.authority_ref IS NOT NULL AND review.policy_result='review_satisfied'
      AND (review.verdict='allow_prior_view' OR (review.verdict='allow' AND r.reviewed_version=r.effective_version));
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Policy evidence unavailable' USING ERRCODE='55000';
  END IF;
  INSERT INTO agent_dispatch_reviews VALUES(request.tenant,request.attempt,request.decision_key,
    receipt.position,receipt.review_evidence_ref,review.authority_ref,pg_current_xact_id());
  RETURN agent_start_approved_attempt(request,proof);
END
$body$;
UPDATE agent_schema_version SET version=75;
--- migration:down
DROP FUNCTION agent_start_policy_attempt(agent_approved_dispatch,agent_dispatch_authority,agent_answer_authority);
DROP TRIGGER agent_review_before_dispatch ON agent_dispatch_approvals;
DROP FUNCTION agent_require_dispatch_review();
DROP TABLE agent_dispatch_reviews;
UPDATE agent_schema_version SET version=74;
--- migration:end
