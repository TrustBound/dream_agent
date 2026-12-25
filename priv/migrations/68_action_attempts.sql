--- migration:up
-- Existing dispatch facts have no recoverable attempt identifier. Keep them
-- intact. Bind new attempts to the exact committed dispatch, never a call ID.
ALTER TABLE agent_action_revisions ADD CONSTRAINT agent_reviewed_details
  UNIQUE(organization,action_ref,revision,details_ref);
CREATE TABLE agent_action_attempts (
  organization text NOT NULL,
  attempt_id uuid NOT NULL,
  action_ref uuid NOT NULL,
  revision uuid NOT NULL,
  details_ref uuid NOT NULL,
  run_id uuid NOT NULL,
  session_id uuid NOT NULL,
  sequence bigint NOT NULL,
  PRIMARY KEY(organization,attempt_id),
  UNIQUE(organization,run_id,session_id,sequence,action_ref,revision),
  FOREIGN KEY(organization,action_ref,revision,details_ref) REFERENCES agent_action_revisions
    (organization,action_ref,revision,details_ref),
  FOREIGN KEY(organization,details_ref) REFERENCES agent_content_records(organization,reference),
  FOREIGN KEY(organization,run_id,session_id,sequence,action_ref,revision)
    REFERENCES agent_tool_dispatches
);
CREATE INDEX agent_attempt_history ON agent_action_attempts(organization,action_ref,revision);
ALTER TABLE agent_action_attempts ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_action_attempts FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_action_attempts USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_preserve_attempts BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_action_attempts
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- Reject a later attempt to reinterpret a previous dispatch. Keep the body
-- locked until admission commits. Its removal does not remove the evidence.
CREATE FUNCTION agent_bind_attempt() RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  PERFORM FROM agent_steps WHERE organization=NEW.organization AND run_id=NEW.run_id
    AND session_id=NEW.session_id AND sequence=NEW.sequence AND payload_ref=NEW.details_ref
    AND kind='tool_call' AND state='started' AND start_transaction=pg_current_xact_id();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Expected the original action dispatch' USING ERRCODE='55000';
  END IF;
  PERFORM FROM agent_content_bodies WHERE organization=NEW.organization
    AND reference=NEW.details_ref FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Missing reviewed details' USING ERRCODE='55000';
  END IF;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_match_attempt BEFORE INSERT ON agent_action_attempts
  FOR EACH ROW EXECUTE FUNCTION agent_bind_attempt();

-- The caller holds current authority, approval and budget checks in this
-- transaction. Destination duplicate protection uses the stable action key.
CREATE FUNCTION agent_start_action_attempt(
  tenant text, member uuid, worker uuid, claim bigint, expected_version uuid,
  action_key uuid, action_revision uuid, details uuid, attempt uuid, provider_call text
) RETURNS agent_action_attempts LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  started agent_steps;
  saved agent_action_attempts;
BEGIN
  started := agent_start_dispatch(tenant,member,worker,claim,expected_version,
                                  action_key,action_revision,details,provider_call);
  INSERT INTO agent_action_attempts VALUES(tenant,attempt,action_key,action_revision,details,
      member,started.session_id,started.sequence) RETURNING * INTO STRICT saved;
  PERFORM agent_lock_worker(tenant,member,worker,claim);
  RETURN saved;
END
$body$;
UPDATE agent_schema_version SET version=68;
--- migration:down
DROP FUNCTION agent_start_action_attempt(text,uuid,uuid,bigint,uuid,uuid,uuid,uuid,uuid,text);
DROP TABLE agent_action_attempts;
DROP FUNCTION agent_bind_attempt();
ALTER TABLE agent_action_revisions DROP CONSTRAINT agent_reviewed_details;
UPDATE agent_schema_version SET version=67;
--- migration:end
