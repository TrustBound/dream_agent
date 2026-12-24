--- migration:up
-- Read in the same consistent snapshot as agent_recovery_sources and
-- agent_recovery_journal. Missing exit evidence does not prove death.
CREATE FUNCTION agent_recovery_processes(tenant text, member uuid, expected_version uuid)
RETURNS TABLE(registered agent_process_starts, recorded agent_process_exits, released agent_tree_releases)
LANGUAGE plpgsql STABLE SECURITY INVOKER AS $body$
DECLARE
  tree_id uuid;
BEGIN
  SELECT r.root_run_id INTO tree_id FROM agent_runs r
    WHERE (r.organization,r.id,r.run_version)=(tenant,member,expected_version);
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Run snapshot unavailable' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  -- The original worker can die before committing an exit. A successor
  -- records the observation under its own generation. Only the registration
  -- identifies the generation that might have released this process.
  RETURN QUERY
    SELECT p,e,t FROM agent_process_starts p
      LEFT JOIN agent_process_exits e ON (e.organization,e.run_id,e.process_id)=
        (p.organization,p.run_id,p.process_id)
      LEFT JOIN agent_tree_releases t ON (t.organization,t.root_run_id,t.generation,t.owner_id)=
        (p.organization,tree_id,p.generation,p.owner_id)
      WHERE (p.organization,p.run_id)=(tenant,member)
      ORDER BY p.generation,p.process_id;
END
$body$;

UPDATE agent_schema_version SET version=38;

--- migration:down
DROP FUNCTION agent_recovery_processes(text,uuid,uuid);
UPDATE agent_schema_version SET version=37;

--- migration:end
