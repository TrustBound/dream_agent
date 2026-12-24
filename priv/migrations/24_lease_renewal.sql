--- migration:up
-- Validate the exact input before any integer conversion. Split off whole
-- UTC days so the remaining microseconds are exact even beyond 2^53, and
-- local summer time never shortens or lengthens an elapsed duration.
CREATE FUNCTION agent_lease_expiry(
  observed timestamptz, duration_microseconds numeric
) RETURNS timestamptz LANGUAGE plpgsql IMMUTABLE AS $body$
DECLARE
  day_microseconds CONSTANT numeric := 86400000000;
  elapsed interval;
  expiry timestamptz;
BEGIN
  IF observed IS NULL OR NOT isfinite(observed)
     OR duration_microseconds IS NULL OR duration_microseconds <= 0
     OR duration_microseconds IN ('NaN'::numeric,'Infinity'::numeric)
     OR duration_microseconds <> trunc(duration_microseconds) THEN
    RAISE EXCEPTION 'Expected a positive whole number of microseconds and finite database time'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  elapsed := make_interval(days => div(duration_microseconds,day_microseconds)::integer)
    + mod(duration_microseconds,day_microseconds)::double precision * interval '1 microsecond';
  expiry := ((observed AT TIME ZONE 'UTC') + elapsed) AT TIME ZONE 'UTC';
  IF NOT isfinite(expiry) OR expiry <= observed THEN
    RAISE EXCEPTION 'Lease expiry outside PostgreSQL timestamp range'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  RETURN expiry;
EXCEPTION WHEN numeric_value_out_of_range OR datetime_field_overflow OR interval_field_overflow THEN
  RAISE EXCEPTION 'Lease expiry outside PostgreSQL timestamp range'
    USING ERRCODE = 'invalid_parameter_value';
END
$body$;

-- A worker cannot revive an expired lease, even when its server ID matches.
CREATE FUNCTION agent_renew_tree(
  tenant text, root_key uuid, worker uuid, claim bigint, duration_microseconds numeric
) RETURNS agent_run_trees LANGUAGE plpgsql AS $body$
DECLARE
  tree agent_run_trees;
  observed timestamptz;
  expiry timestamptz;
BEGIN
  SELECT * INTO tree FROM agent_run_trees
    WHERE organization=tenant AND root_run_id=root_key FOR UPDATE;
  observed := clock_timestamp();
  IF NOT FOUND OR worker IS NULL OR tree.owner IS DISTINCT FROM worker
     OR tree.generation IS DISTINCT FROM claim OR tree.lease_until <= observed THEN
    RAISE EXCEPTION 'No current ownership of the run tree' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  expiry := agent_lease_expiry(observed,duration_microseconds);
  UPDATE agent_run_trees SET lease_until=expiry
    WHERE organization=tenant AND root_run_id=root_key RETURNING * INTO STRICT tree;
  RETURN tree;
END
$body$;

UPDATE agent_schema_version SET version = 24;

--- migration:down
DROP FUNCTION agent_renew_tree(text,uuid,uuid,bigint,numeric);
DROP FUNCTION agent_lease_expiry(timestamptz,numeric);
UPDATE agent_schema_version SET version = 23;

--- migration:end
