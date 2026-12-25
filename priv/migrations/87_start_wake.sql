--- migration:up
-- Initial version identifies the original ready transition. Topic dispatch
-- already binds a separate wake to the delivery and its subscriber run.
CREATE FUNCTION agent_queue_start() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  PERFORM agent_enqueue_wakeup(NEW.organization,
    ROW(NEW.run_version,NEW.id,'run_start')::agent_work_target,NEW.root_run_id,NEW.created_at);
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_record_run_start AFTER INSERT ON agent_runs
  FOR EACH ROW WHEN (NEW.status='ready' AND NEW.caused_by_message IS NULL)
  EXECUTE FUNCTION agent_queue_start();
UPDATE agent_schema_version SET version = 87;

--- migration:down
DROP TRIGGER agent_record_run_start ON agent_runs;
DROP FUNCTION agent_queue_start();
UPDATE agent_schema_version SET version = 86;

--- migration:end
