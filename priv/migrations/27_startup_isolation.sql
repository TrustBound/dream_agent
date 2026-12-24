--- migration:up
CREATE TYPE agent_isolation_result AS ENUM ('isolated','hidden','exposed','inactive');

-- Exercise actual scoped access as the caller. Require a clean transaction
-- on the connection used by the managed runtime. The inner block rolls
-- back the probe row and both settings even when the caller commits.
CREATE FUNCTION agent_probe_isolation(probe uuid)
RETURNS agent_isolation_result LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  first_tenant text := 'dream_agent.probe.a.' || probe::text;
  second_tenant text := 'dream_agent.probe.b.' || probe::text;
  observed agent_isolation_result;
BEGIN
  BEGIN
    PERFORM agent_use_organization(first_tenant);
    INSERT INTO agent_sessions(id,organization,created_by,input_order)
      VALUES(probe,first_tenant,current_user,'shared');
    IF NOT EXISTS (SELECT FROM agent_sessions WHERE id=probe) THEN
      observed := 'hidden';
    ELSE
      PERFORM agent_use_organization(second_tenant);
      -- Deliberately omit the organization predicate to test the policy.
      IF EXISTS (SELECT FROM agent_sessions WHERE id=probe) THEN
        observed := 'exposed';
      ELSIF NOT EXISTS (
        SELECT FROM pg_catalog.pg_class c
        WHERE c.oid='agent_sessions'::regclass AND c.relrowsecurity AND c.relforcerowsecurity
          AND pg_catalog.row_security_active(c.oid)
      ) THEN
        observed := 'inactive';
      ELSE
        observed := 'isolated';
      END IF;
    END IF;
    RAISE EXCEPTION 'Roll back the completed isolation probe' USING ERRCODE='DA001';
  EXCEPTION WHEN SQLSTATE 'DA001' THEN
    IF observed IS NULL THEN RAISE; END IF;
  END;
  RETURN observed;
END
$body$;

UPDATE agent_schema_version SET version = 27;

--- migration:down
DROP FUNCTION agent_probe_isolation(uuid);
DROP TYPE agent_isolation_result;
UPDATE agent_schema_version SET version = 26;

--- migration:end
