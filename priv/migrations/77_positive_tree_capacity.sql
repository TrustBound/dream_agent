--- migration:up
-- Old snapshots can still be read or cancelled. Check new runs and
-- explicit writes of the limits document without rewriting history.
CREATE FUNCTION agent_validate_tree_capacity() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  capacity jsonb := NEW.limits->'concurrent_agents';
BEGIN
  IF capacity IS NOT NULL THEN
    IF jsonb_typeof(capacity) <> 'number' THEN
      RAISE EXCEPTION 'Invalid tree capacity' USING ERRCODE='23514';
    END IF;
    IF capacity::numeric <= 0 OR trunc(capacity::numeric) <> capacity::numeric THEN
      RAISE EXCEPTION 'Invalid tree capacity' USING ERRCODE='23514';
    END IF;
  END IF;
  RETURN NEW;
END
$body$;

CREATE TRIGGER agent_require_tree_capacity BEFORE INSERT OR UPDATE OF limits ON agent_runs
  FOR EACH ROW EXECUTE FUNCTION agent_validate_tree_capacity();

UPDATE agent_schema_version SET version = 77;

--- migration:down
DROP TRIGGER agent_require_tree_capacity ON agent_runs;
DROP FUNCTION agent_validate_tree_capacity();
UPDATE agent_schema_version SET version = 76;
--- migration:end
