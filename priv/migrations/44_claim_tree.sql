--- migration:up
-- Lock before observing time. Even a returning server needs a new fence.
CREATE FUNCTION agent_claim_tree(
  tenant text, root_key uuid, worker uuid, duration_microseconds numeric
) RETURNS agent_run_trees LANGUAGE plpgsql AS $body$
DECLARE
  tree agent_run_trees;
  observed timestamptz;
  expiry timestamptz;
BEGIN
  SELECT * INTO tree FROM agent_run_trees
    WHERE organization=tenant AND root_run_id=root_key FOR UPDATE;
  observed := clock_timestamp();
  IF NOT FOUND OR worker IS NULL OR tree.lease_until > observed THEN
    RAISE EXCEPTION 'Run tree unavailable for claim' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  expiry := agent_lease_expiry(observed,duration_microseconds);
  -- Native bigint addition raises 22003 before any field can change.
  UPDATE agent_run_trees SET owner=worker, generation=tree.generation+1, lease_until=expiry
    WHERE organization=tenant AND root_run_id=root_key RETURNING * INTO STRICT tree;
  RETURN tree;
END
$body$;

UPDATE agent_schema_version SET version = 44;

--- migration:down
DROP FUNCTION agent_claim_tree(text, uuid, uuid, numeric);
UPDATE agent_schema_version SET version = 43;

--- migration:end
