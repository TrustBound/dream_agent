--- migration:up
-- Supply the original transaction and reservation, never a new admission.
-- The caller must authorize the read. A historical receipt grants no rights.
CREATE FUNCTION agent_load_work_receipt(original agent_work_admission)
RETURNS SETOF agent_work_receipts
LANGUAGE sql STABLE STRICT SECURITY INVOKER AS $body$
  SELECT r.* FROM agent_work_receipts r
  WHERE r.organization=(original).organization
    AND r.worker=(original).worker
    AND r.capacity_ref=(original).capacity_ref
    AND r.checked_in=(original).checked_in
    AND r.checked_in IS DISTINCT FROM pg_current_xact_id_if_assigned()
    AND r.trigger_id=(original).trigger_id
    AND r.target_id=(original).target_id
    AND r.root_run_id=(original).tree_id
    AND r.run_version=(original).run_version
    AND r.observed_generation=(original).observed_generation
    AND (original).eligible IS TRUE
$body$;

UPDATE agent_schema_version SET version = 61;

--- migration:down
DROP FUNCTION agent_load_work_receipt(agent_work_admission);
UPDATE agent_schema_version SET version = 60;

--- migration:end
