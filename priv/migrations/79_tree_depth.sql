--- migration:up
-- Retain the original wire value for a root-only tree. Historical limits
-- remain readable. Validate new runs and explicit writes of the document.
CREATE FUNCTION agent_validate_tree_depth() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  levels jsonb := NEW.limits->'depth';
BEGIN
  IF levels IS NOT NULL THEN
    IF jsonb_typeof(levels) <> 'number' THEN
      RAISE EXCEPTION 'Invalid tree depth' USING ERRCODE='23514';
    END IF;
    IF levels::numeric < 0 OR trunc(levels::numeric) <> levels::numeric THEN
      RAISE EXCEPTION 'Invalid tree depth' USING ERRCODE='23514';
    END IF;
  END IF;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_require_tree_depth BEFORE INSERT OR UPDATE OF limits ON agent_runs
  FOR EACH ROW EXECUTE FUNCTION agent_validate_tree_depth();
UPDATE agent_schema_version SET version=79;
--- migration:down
DROP TRIGGER agent_require_tree_depth ON agent_runs;
DROP FUNCTION agent_validate_tree_depth();
UPDATE agent_schema_version SET version=78;
--- migration:end
