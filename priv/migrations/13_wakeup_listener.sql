--- migration:up
-- Hints are visible to listeners outside the row policy. Carry no data.
-- The journal, timer or delivery transaction owns the work and notification.
CREATE FUNCTION agent_signal_work() RETURNS trigger
LANGUAGE plpgsql AS $signal$
BEGIN
  NOTIFY dream_agent_wakeups;
  RETURN NULL;
END
$signal$;

CREATE TRIGGER agent_signal_insert
AFTER INSERT ON agent_wakeups
FOR EACH ROW WHEN (NEW.disposition = 'ready')
EXECUTE FUNCTION agent_signal_work();

CREATE TRIGGER agent_signal_release
AFTER UPDATE OF disposition ON agent_wakeups
FOR EACH ROW WHEN (NEW.disposition = 'ready' AND OLD.disposition IS DISTINCT FROM NEW.disposition)
EXECUTE FUNCTION agent_signal_work();

-- Discovery is a hint too. Preserve every cause and target. The claiming
-- transaction must recheck availability, ownership and session eligibility.
CREATE INDEX agent_ready_work ON agent_wakeups (organization, trigger_id, target_id)
  WHERE disposition = 'ready';

CREATE FUNCTION agent_ready_wakeups() RETURNS SETOF agent_wakeups
LANGUAGE sql STABLE SECURITY INVOKER AS $body$
  SELECT * FROM agent_wakeups WHERE disposition = 'ready';
$body$;

UPDATE agent_schema_version SET version = 13;

--- migration:down
DROP FUNCTION agent_ready_wakeups();
DROP INDEX agent_ready_work;
DROP TRIGGER agent_signal_release ON agent_wakeups;
DROP TRIGGER agent_signal_insert ON agent_wakeups;
DROP FUNCTION agent_signal_work();
UPDATE agent_schema_version SET version = 12;

--- migration:end
