--- migration:up
-- The trusted adapter verifies the recorded failure, prior exposure,
-- freshly authorized input and gate admission in the dispatch transaction.
CREATE TYPE agent_fallback_target AS (
  organization text, run_id uuid, run_version uuid, sequence bigint,
  original agent_billable_dispatch, destination agent_billable_dispatch,
  failure_ref uuid, request_ref uuid
);
CREATE TYPE agent_fallback_grant AS (
  checked_in xid8, permitted boolean, authority_ref uuid, approved agent_fallback_target,
  catalog text, charges agent_budget_charge[]
);

-- Both billable attempts must belong to the same journaled model step.
-- Keep only references to removable request and failure content.
CREATE TABLE agent_model_switches (
  organization text NOT NULL,
  run_id uuid NOT NULL,
  run_version uuid NOT NULL,
  session_id uuid NOT NULL,
  sequence bigint NOT NULL,
  original_attempt uuid NOT NULL,
  original_provider text NOT NULL,
  original_model text NOT NULL,
  destination_attempt uuid NOT NULL,
  destination_provider text NOT NULL,
  destination_model text NOT NULL,
  failure_ref uuid NOT NULL,
  request_ref uuid NOT NULL,
  authority_ref uuid NOT NULL,
  owner_id uuid NOT NULL,
  generation bigint NOT NULL,
  PRIMARY KEY (organization,destination_attempt),
  CHECK (original_attempt<>destination_attempt),
  FOREIGN KEY (organization,original_attempt,session_id,sequence,run_id,original_provider,original_model)
    REFERENCES agent_billable_attempts(organization,attempt_id,session_id,sequence,run_id,provider,model),
  FOREIGN KEY (organization,destination_attempt,session_id,sequence,run_id,destination_provider,destination_model)
    REFERENCES agent_billable_attempts(organization,attempt_id,session_id,sequence,run_id,provider,model)
);
CREATE INDEX agent_model_step_switches ON agent_model_switches(organization,run_id,session_id,sequence);
ALTER TABLE agent_model_switches ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_model_switches FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_model_switches
  USING (organization=NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime'));
CREATE TRIGGER agent_preserve_model_switch
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_model_switches
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- Only a newly committed admission can precede a send. Recover an uncertain
-- commit by destination attempt ID, never by repeating the send.
CREATE FUNCTION agent_start_fallback(
  target agent_fallback_target, worker uuid, claim bigint, basis agent_fallback_grant
) RETURNS agent_model_switches LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  member agent_runs;
  prior agent_billable_dispatch := target.original;
  next_call agent_billable_dispatch := target.destination;
  saved agent_model_switches;
BEGIN
  IF basis.checked_in IS DISTINCT FROM pg_current_xact_id() OR basis.permitted IS NOT TRUE
     OR basis.authority_ref IS NULL OR basis.approved IS DISTINCT FROM target
     OR target.failure_ref IS NULL OR target.request_ref IS NULL THEN
    RAISE EXCEPTION 'Missing current fallback authority' USING ERRCODE='42501';
  END IF;
  member := agent_lock_worker(target.organization,target.run_id,worker,claim);
  IF member.run_version IS DISTINCT FROM target.run_version OR member.status<>'running' THEN
    RAISE EXCEPTION 'Fallback run changed' USING ERRCODE='55000';
  END IF;
  PERFORM FROM agent_steps s JOIN agent_billable_attempts a
    ON (a.organization,a.session_id,a.sequence,a.run_id)=(s.organization,s.session_id,s.sequence,s.run_id)
    WHERE (s.organization,s.session_id,s.sequence,s.run_id)=
          (member.organization,member.session_id,target.sequence,member.id)
      AND s.definition_version=member.definition_version AND s.kind='model_call' AND s.state='started'
      AND s.start_transaction IS DISTINCT FROM pg_current_xact_id()
      AND (a.attempt_id,a.provider,a.model)=(prior.attempt_id,prior.provider,prior.model)
    FOR UPDATE OF s;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Fallback source unavailable' USING ERRCODE='55000';
  END IF;
  INSERT INTO agent_billable_attempts(organization,attempt_id,run_id,session_id,sequence,provider,model,started_at)
    VALUES(member.organization,next_call.attempt_id,member.id,member.session_id,target.sequence,
      next_call.provider,next_call.model,clock_timestamp());
  PERFORM agent_admit_budgets(member.organization,next_call.attempt_id,worker,claim,basis.catalog,basis.charges);
  INSERT INTO agent_model_switches(organization,run_id,run_version,session_id,sequence,
    original_attempt,original_provider,original_model,destination_attempt,destination_provider,destination_model,
    failure_ref,request_ref,authority_ref,owner_id,generation)
    VALUES(member.organization,member.id,member.run_version,member.session_id,target.sequence,
      prior.attempt_id,prior.provider,prior.model,next_call.attempt_id,next_call.provider,next_call.model,
      target.failure_ref,target.request_ref,basis.authority_ref,worker,claim)
    RETURNING * INTO STRICT saved;
  PERFORM agent_lock_worker(member.organization,member.id,worker,claim);
  RETURN saved;
END
$body$;
UPDATE agent_schema_version SET version = 57;

--- migration:down
DROP FUNCTION agent_start_fallback(agent_fallback_target,uuid,bigint,agent_fallback_grant);
DROP TABLE agent_model_switches;
DROP TYPE agent_fallback_grant;
DROP TYPE agent_fallback_target;
UPDATE agent_schema_version SET version = 56;

--- migration:end
