--- migration:up
-- Keep message keys, subjects, payloads and display names out of audit events.
-- The actor here identifies an operational source, never a permission grant.
CREATE FUNCTION agent_audit_publication() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  path uuid[] := '{}';
BEGIN
  IF NEW.caused_by_run IS NOT NULL THEN
    SELECT agent_refs INTO STRICT path FROM agent_runs
      WHERE organization=NEW.organization AND id=NEW.caused_by_run;
  END IF;
  INSERT INTO agent_audit(id,organization,run_id,actor,agent_refs,event,target,outcome,at)
    VALUES(gen_random_uuid(),NEW.organization,NEW.caused_by_run,NEW.publisher_ref::text,
      path,'message.publication',NEW.id::text,NEW.status,NEW.published_at);
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_record_publication AFTER INSERT ON agent_topic_messages
  FOR EACH ROW EXECUTE FUNCTION agent_audit_publication();

CREATE FUNCTION agent_audit_delivery() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  path uuid[] := '{}';
BEGIN
  IF NEW.run_id IS NOT NULL THEN
    SELECT agent_refs INTO STRICT path FROM agent_runs
      WHERE organization=NEW.organization AND id=NEW.run_id;
  END IF;
  INSERT INTO agent_audit(id,organization,run_id,actor,agent_refs,event,target,outcome,at)
    VALUES(gen_random_uuid(),NEW.organization,NEW.run_id,NEW.agent_ref::text,
      path,'message.delivery',NEW.id::text,NEW.status,clock_timestamp());
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_record_delivery AFTER INSERT ON agent_deliveries
  FOR EACH ROW EXECUTE FUNCTION agent_audit_delivery();
CREATE TRIGGER agent_record_delivery_transition AFTER UPDATE OF status ON agent_deliveries
  FOR EACH ROW WHEN (NEW.status IS DISTINCT FROM OLD.status) EXECUTE FUNCTION agent_audit_delivery();
UPDATE agent_schema_version SET version = 85;

--- migration:down
DROP TRIGGER agent_record_delivery_transition ON agent_deliveries;
DROP TRIGGER agent_record_delivery ON agent_deliveries;
DROP TRIGGER agent_record_publication ON agent_topic_messages;
DROP FUNCTION agent_audit_delivery();
DROP FUNCTION agent_audit_publication();
UPDATE agent_schema_version SET version = 84;

--- migration:end
