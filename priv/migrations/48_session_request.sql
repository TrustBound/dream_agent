--- migration:up
-- Only a trusted adapter can supply this proof. Recheck the caller's
-- current access with the permission source protected through commit.
CREATE TYPE agent_session_authority AS (
  checked_in xid8, caller agent_respondent, session_id uuid, authority_ref uuid, allowed boolean
);

-- Lock the session before resolving its speaker. The caller is authenticated
-- independently of the authorization record and may differ from created_by.
CREATE FUNCTION agent_load_session_request(
  caller agent_respondent, session_key uuid, proof agent_session_authority
) RETURNS TABLE(organization text, session_id uuid, active_agent uuid, input_order text)
LANGUAGE plpgsql AS $body$
BEGIN
  IF proof.checked_in IS DISTINCT FROM pg_current_xact_id() OR proof.allowed IS NOT TRUE
     OR proof.caller IS DISTINCT FROM caller OR proof.session_id IS DISTINCT FROM session_key
     OR proof.authority_ref IS NULL OR caller.organization IS NULL
     OR (caller.submitter IS NULL AND caller.authority_agent_ref IS NULL) THEN
    RAISE EXCEPTION 'Missing current session access' USING ERRCODE='42501';
  END IF;
  RETURN QUERY SELECT s.organization,s.id,s.active_agent,s.input_order FROM agent_sessions s
    WHERE s.organization=caller.organization AND s.id=session_key AND s.active_agent IS NOT NULL
    FOR UPDATE OF s;
END
$body$;

-- Store the speaker selected by the authorized handoff transaction. The
-- run's newly saved pin is authoritative, never a display name or request.
CREATE FUNCTION agent_save_speaker(
  tenant text, member uuid, worker uuid, claim bigint, version_key uuid, prior_agent uuid
) RETURNS uuid LANGUAGE plpgsql AS $body$
DECLARE
  selected agent_runs;
  speaker uuid;
BEGIN
  selected := agent_lock_worker(tenant,member,worker,claim);
  IF selected.run_version IS DISTINCT FROM version_key THEN
    RAISE EXCEPTION 'Run version changed' USING ERRCODE='55000';
  END IF;
  UPDATE agent_sessions s SET active_agent=selected.agent_ref
    WHERE s.organization=tenant AND s.id=selected.session_id
      AND s.active_agent IS NOT DISTINCT FROM prior_agent
    RETURNING s.active_agent INTO speaker;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Session speaker changed' USING ERRCODE='55000';
  END IF;
  PERFORM agent_lock_worker(tenant,member,worker,claim);
  RETURN speaker;
END
$body$;

UPDATE agent_schema_version SET version = 48;

--- migration:down
DROP FUNCTION agent_save_speaker(text,uuid,uuid,bigint,uuid,uuid);
DROP FUNCTION agent_load_session_request(agent_respondent,uuid,agent_session_authority);
DROP TYPE agent_session_authority;
UPDATE agent_schema_version SET version = 47;

--- migration:end
