--- migration:up
-- Link opaque version IDs in transition order. A version is scoped to a run,
-- and a worker, server or notification does not define the caller's cursor.
CREATE TABLE agent_wait_history (
  organization text NOT NULL,
  run_id uuid NOT NULL,
  prior_version uuid NOT NULL,
  next_version uuid NOT NULL,
  written_in xid8 NOT NULL,
  status text NOT NULL,
  PRIMARY KEY (organization,run_id,prior_version),
  FOREIGN KEY (organization,run_id,prior_version) REFERENCES agent_retired_run_versions
);
ALTER TABLE agent_wait_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_wait_history FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_wait_history
  USING (organization=NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime'));
CREATE TRIGGER agent_keep_wait_history BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_wait_history
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

CREATE FUNCTION agent_record_wait_transition() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  INSERT INTO agent_wait_history VALUES
    (OLD.organization,OLD.id,OLD.run_version,NEW.run_version,pg_current_xact_id(),NEW.status);
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_wait_transition AFTER UPDATE ON agent_runs
  FOR EACH ROW WHEN (OLD.run_version IS DISTINCT FROM NEW.run_version)
  EXECUTE FUNCTION agent_record_wait_transition();

CREATE TYPE agent_return_when AS ENUM ('on_pause_or_finish','on_finish');

-- Query from the accepted version under a fresh authorized read. Only the
-- last version in each committed transaction could be observed externally.
CREATE FUNCTION agent_observe_run(
  tenant text, member uuid, accepted uuid, choice agent_return_when
) RETURNS uuid LANGUAGE plpgsql STABLE SECURITY INVOKER AS $body$
DECLARE
  cursor_version uuid := accepted;
  transition agent_wait_history;
  candidate uuid;
  candidate_tx xid8;
BEGIN
  IF choice IS NULL THEN
    RAISE EXCEPTION 'Missing wait choice' USING ERRCODE='not_null_violation';
  END IF;
  LOOP
    SELECT * INTO transition FROM agent_wait_history
      WHERE (organization,run_id,prior_version)=(tenant,member,cursor_version);
    IF NOT FOUND OR transition.written_in=pg_current_xact_id_if_assigned()
       OR (candidate IS NOT NULL AND candidate_tx<>transition.written_in) THEN
      RETURN candidate;
    END IF;
    cursor_version := transition.next_version;
    candidate_tx := transition.written_in;
    candidate := CASE WHEN transition.status='finished' OR
      (transition.status='waiting' AND choice='on_pause_or_finish') THEN cursor_version END;
  END LOOP;
END
$body$;
UPDATE agent_schema_version SET version = 52;

--- migration:down
DROP FUNCTION agent_observe_run(text,uuid,uuid,agent_return_when);
DROP TYPE agent_return_when;
DROP TRIGGER agent_wait_transition ON agent_runs;
DROP FUNCTION agent_record_wait_transition();
DROP TABLE agent_wait_history;
UPDATE agent_schema_version SET version = 51;

--- migration:end
