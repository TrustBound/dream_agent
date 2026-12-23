--- migration:up
-- Sessions may span many runs and a tree may have many owners. Neither
-- determines who drives this run, its current version or a caller's wait.
CREATE FUNCTION agent_load_driver(tenant text, run_key uuid)
RETURNS TABLE (driver text, run_version uuid, status text, definition_version text)
LANGUAGE sql STABLE AS $body$
  SELECT r.driver, r.run_version, r.status, r.definition_version
    FROM agent_runs r WHERE r.organization = tenant AND r.id = run_key
$body$;

-- Remember previous versions on transition, including the first change of
-- a run created before this migration. No cross-tenant backfill is needed.
CREATE TABLE agent_retired_run_versions (
  organization text NOT NULL,
  run_id uuid NOT NULL,
  run_version uuid NOT NULL,
  PRIMARY KEY (organization, run_id, run_version),
  FOREIGN KEY (organization, run_id) REFERENCES agent_runs (organization, id)
);
ALTER TABLE agent_retired_run_versions ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_retired_run_versions FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_retired_run_versions
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );
CREATE TRIGGER agent_preserve_retired_versions
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_retired_run_versions
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

CREATE FUNCTION agent_guard_run_version() RETURNS trigger
LANGUAGE plpgsql AS $body$
BEGIN
  IF NEW.driver IS DISTINCT FROM OLD.driver THEN
    RAISE EXCEPTION 'The run entry point selected the driver' USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.run_version IS DISTINCT FROM OLD.run_version THEN
    INSERT INTO agent_retired_run_versions (organization, run_id, run_version)
      VALUES (OLD.organization, OLD.id, OLD.run_version);
    IF EXISTS (SELECT FROM agent_retired_run_versions v
               WHERE v.organization = NEW.organization AND v.run_id = NEW.id
                 AND v.run_version = NEW.run_version) THEN
      RAISE EXCEPTION 'The run version has already been used' USING ERRCODE = 'check_violation';
    END IF;
  ELSIF ROW(NEW.status, NEW.turn, NEW.definition_version, NEW.agent_ref, NEW.outcome, NEW.finished_at)
     IS DISTINCT FROM
        ROW(OLD.status, OLD.turn, OLD.definition_version, OLD.agent_ref, OLD.outcome, OLD.finished_at) THEN
    RAISE EXCEPTION 'An execution transition needs a fresh run version'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$body$;

CREATE TRIGGER agent_run_transitions
  BEFORE UPDATE ON agent_runs FOR EACH ROW EXECUTE FUNCTION agent_guard_run_version();

UPDATE agent_schema_version SET version = 7;

--- migration:down
DROP TRIGGER agent_run_transitions ON agent_runs;
DROP FUNCTION agent_guard_run_version();
DROP TABLE agent_retired_run_versions;
DROP FUNCTION agent_load_driver(text, uuid);
UPDATE agent_schema_version SET version = 6;

--- migration:end
