--- migration:up
-- A trusted writer takes the worker and current authorization locks, then
-- binds the validated transaction to the exact proposed dispatch.
CREATE TYPE agent_approved_dispatch AS (
  tenant text, member uuid, worker uuid, claim bigint, run_version uuid,
  decision_key uuid, approval_key uuid, effective agent_action_revisions,
  policy agent_revision_policy, attempt uuid, provider_call text
);
CREATE TYPE agent_dispatch_authority AS (
  checked_in xid8, dispatch agent_approved_dispatch, authority_ref uuid,
  allowed boolean
);
CREATE TABLE agent_dispatch_approvals (
  organization text NOT NULL, attempt_id uuid NOT NULL, decision_id uuid NOT NULL,
  position bigint NOT NULL, authority_ref uuid NOT NULL,
  PRIMARY KEY(organization,attempt_id,decision_id,position),
  FOREIGN KEY(organization,attempt_id) REFERENCES agent_action_attempts,
  FOREIGN KEY(organization,decision_id,position) REFERENCES agent_decision_records(organization,decision_id,position)
);
ALTER TABLE agent_dispatch_approvals ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_dispatch_approvals FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_dispatch_approvals USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_keep_dispatch_approvals BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_dispatch_approvals FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
CREATE FUNCTION agent_start_approved_attempt(request agent_approved_dispatch, proof agent_dispatch_authority)
RETURNS agent_action_attempts LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  saved agent_action_attempts;
  binding agent_action_revisions := request.effective;
BEGIN
  IF proof.checked_in IS DISTINCT FROM pg_current_xact_id()
     OR proof.dispatch IS DISTINCT FROM request OR proof.authority_ref IS NULL
     OR proof.allowed IS NOT TRUE THEN
    RAISE EXCEPTION 'Dispatch authority unavailable' USING ERRCODE='55000';
  END IF;
  PERFORM agent_lock_worker(request.tenant,request.member,request.worker,request.claim);
  IF agent_check_approval_revision(request.tenant,request.decision_key,
        request.approval_key,binding,request.policy) IS DISTINCT FROM 'same_revision' THEN
    RAISE EXCEPTION 'Approval does not cover this revision' USING ERRCODE='55000';
  END IF;
  saved := agent_start_action_attempt(request.tenant,request.member,request.worker,request.claim,
    request.run_version,binding.action_ref,binding.revision,binding.details_ref,
    request.attempt,request.provider_call);
  INSERT INTO agent_dispatch_approvals
    SELECT organization,request.attempt,decision_id,position,proof.authority_ref
      FROM agent_decision_records WHERE organization=request.tenant
        AND decision_id=request.decision_key AND id=request.approval_key;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Missing approval history' USING ERRCODE='55000';
  END IF;
  PERFORM agent_lock_worker(request.tenant,request.member,request.worker,request.claim);
  RETURN saved;
END
$body$;
UPDATE agent_schema_version SET version=74;
--- migration:down
DROP FUNCTION agent_start_approved_attempt(agent_approved_dispatch,agent_dispatch_authority);
DROP TABLE agent_dispatch_approvals;
DROP TYPE agent_dispatch_authority,agent_approved_dispatch;
UPDATE agent_schema_version SET version=73;
--- migration:end
