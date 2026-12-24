--- migration:up
-- Scope is a second line of defense for trusted adapters. The harness
-- authenticates the caller and resolves the organization before binding it.
CREATE FUNCTION agent_check_scope_role() RETURNS void
LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  IF NOT EXISTS (
    SELECT FROM pg_catalog.pg_roles
    WHERE rolname = current_user AND NOT rolsuper AND NOT rolbypassrls
  ) THEN
    RAISE EXCEPTION 'The current role bypasses row security'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
END
$body$;

CREATE FUNCTION agent_use_organization(tenant text) RETURNS void
LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  PERFORM agent_check_scope_role();
  IF NULLIF(tenant, '') IS NULL THEN
    RAISE EXCEPTION 'Missing organization scope'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  PERFORM pg_catalog.set_config('dream_agent.scope', '', true);
  PERFORM pg_catalog.set_config('dream_agent.organization', tenant, true);
END
$body$;

CREATE FUNCTION agent_use_runtime_scope() RETURNS void
LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  PERFORM agent_check_scope_role();
  IF current_user <> 'agent_runtime' THEN
    RAISE EXCEPTION 'Runtime coordination requires the runtime role'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  PERFORM pg_catalog.set_config('dream_agent.organization', '', true);
  PERFORM pg_catalog.set_config('dream_agent.scope', 'runtime', true);
END
$body$;

-- This procedure owns its transaction, so it binds scope internally.
CREATE OR REPLACE PROCEDURE agent_commit_journal(
  IN starts agent_batch_start[], IN finishes agent_batch_finish[],
  OUT started agent_steps[], OUT finished agent_steps[]
) LANGUAGE plpgsql AS $body$
BEGIN
  IF current_user = 'agent_runtime' THEN
    PERFORM agent_use_runtime_scope();
  END IF;
  SELECT b.started, b.finished INTO started, finished FROM agent_flush_journal(starts, finishes) b;
  COMMIT;
END
$body$;

UPDATE agent_schema_version SET version = 26;

--- migration:down
CREATE OR REPLACE PROCEDURE agent_commit_journal(
  IN starts agent_batch_start[], IN finishes agent_batch_finish[],
  OUT started agent_steps[], OUT finished agent_steps[]
) LANGUAGE plpgsql AS $body$
BEGIN
  IF current_user = 'agent_runtime' THEN
    SET LOCAL dream_agent.scope = 'runtime';
  END IF;
  SELECT b.started, b.finished INTO started, finished FROM agent_flush_journal(starts, finishes) b;
  COMMIT;
END
$body$;

DROP FUNCTION agent_use_runtime_scope();
DROP FUNCTION agent_use_organization(text);
DROP FUNCTION agent_check_scope_role();
UPDATE agent_schema_version SET version = 25;

--- migration:end
