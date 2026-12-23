--- migration:up
-- Keep provider references out of the lasting feed and audit. Sources are
-- ordered identities supplied after the application's audience check.
CREATE TABLE agent_provider_states (
  organization text NOT NULL,
  run_id uuid NOT NULL,
  id uuid NOT NULL,
  attached_version uuid NOT NULL,
  provider text NOT NULL CHECK (provider <> ''),
  context_key text NOT NULL,
  response_id text NOT NULL CHECK (response_id <> ''),
  sources text[] NOT NULL CHECK (
    cardinality(sources) > 0 AND array_ndims(sources) = 1
    AND array_position(sources,NULL) IS NULL AND array_position(sources,'') IS NULL
  ),
  pending jsonb NOT NULL CHECK (jsonb_typeof(pending) = 'array'),
  PRIMARY KEY (organization, run_id, id),
  UNIQUE (organization, run_id, attached_version),
  UNIQUE (organization, run_id, provider, response_id),
  FOREIGN KEY (organization,run_id) REFERENCES agent_runs (organization,id)
);
ALTER TABLE agent_provider_states ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_provider_states FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_provider_states
  USING (organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime'));

-- A pre-existing reference has no verified source binding. Preserve the
-- historical value but never resolve it without a matching scoped record.
ALTER TABLE agent_runs ADD CONSTRAINT provider_state_owner
  FOREIGN KEY (organization,id,provider_state_ref)
  REFERENCES agent_provider_states (organization,run_id,id) NOT VALID;

CREATE FUNCTION agent_check_provider_reference() RETURNS trigger
LANGUAGE plpgsql AS $body$
BEGIN
  IF NEW.provider_state_ref IS NOT DISTINCT FROM OLD.provider_state_ref THEN
    RETURN NEW;
  END IF;
  IF NEW.run_version = OLD.run_version OR
     (NEW.provider_state_ref IS NOT NULL AND NOT EXISTS (
       SELECT FROM agent_provider_states p
        WHERE (p.organization,p.run_id,p.id,p.attached_version)
            = (NEW.organization,NEW.id,NEW.provider_state_ref,NEW.run_version)
     )) THEN
    RAISE EXCEPTION 'Provider state is not bound to the new run version'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_provider_reference_change BEFORE UPDATE OF provider_state_ref
  ON agent_runs FOR EACH ROW EXECUTE FUNCTION agent_check_provider_reference();

-- State is inserted as a new snapshot. Removal can delete detached payloads.
CREATE TRIGGER agent_no_provider_rewrite BEFORE UPDATE ON agent_provider_states
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

CREATE FUNCTION agent_save_provider_state(
  tenant text, run_key uuid, worker uuid, claim bigint,
  expected_version uuid, next_version uuid, state_key uuid,
  provider_name text, scope_key text, external_id text,
  source_ids text[], calls jsonb
) RETURNS void LANGUAGE plpgsql AS $body$
DECLARE
  selected agent_runs;
BEGIN
  selected := agent_lock_worker(tenant,run_key,worker,claim);
  IF selected.run_version IS DISTINCT FROM expected_version
     OR next_version IS NOT DISTINCT FROM expected_version THEN
    RAISE EXCEPTION 'Stale run version' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF jsonb_typeof(calls) IS DISTINCT FROM 'array' OR EXISTS (
    SELECT FROM jsonb_array_elements(calls) AS c(item)
      WHERE jsonb_typeof(item->'call_id') IS DISTINCT FROM 'string'
         OR jsonb_typeof(item->'name') IS DISTINCT FROM 'string'
         OR item->>'call_id' = '' OR item->>'name' = ''
         OR item <> jsonb_build_object('call_id',item->'call_id','name',item->'name')
  ) OR EXISTS (
    SELECT FROM jsonb_array_elements(calls) AS c(item)
      GROUP BY item->>'call_id' HAVING count(*) > 1
  ) THEN
    RAISE EXCEPTION 'Expected unique pending call identities' USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO agent_provider_states
    (organization,run_id,id,attached_version,provider,context_key,response_id,sources,pending)
    VALUES (tenant,run_key,state_key,next_version,provider_name,scope_key,external_id,source_ids,calls);
  UPDATE agent_runs SET provider_state_ref = state_key, run_version = next_version
    WHERE organization = tenant AND id = run_key;
END
$body$;

-- Match the live pointer, not a caller-selected historical record. A miss
-- requires a fresh authorized replay, never a delta without its context.
CREATE FUNCTION agent_load_provider_state(
  tenant text, run_key uuid, expected_version uuid, provider_name text,
  scope_key text, permitted_sources text[]
) RETURNS TABLE (state_ref uuid, response_id text, sources text[], pending jsonb)
LANGUAGE sql STABLE AS $body$
  SELECT p.id,p.response_id,p.sources,p.pending FROM agent_runs r
    JOIN agent_provider_states p ON (p.organization,p.run_id,p.id)
      = (r.organization,r.id,r.provider_state_ref)
    WHERE r.organization = tenant AND r.id = run_key AND r.run_version = expected_version
      AND p.provider = provider_name AND p.context_key = scope_key AND p.sources = permitted_sources
$body$;

CREATE FUNCTION agent_clear_provider_state(
  tenant text, run_key uuid, worker uuid, claim bigint, expected_version uuid, next_version uuid
) RETURNS void LANGUAGE plpgsql AS $body$
DECLARE
  selected agent_runs;
BEGIN
  selected := agent_lock_worker(tenant,run_key,worker,claim);
  IF selected.run_version IS DISTINCT FROM expected_version
     OR next_version IS NOT DISTINCT FROM expected_version THEN
    RAISE EXCEPTION 'Stale run version' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  UPDATE agent_runs SET provider_state_ref = NULL,run_version = next_version
    WHERE organization = tenant AND id = run_key;
END
$body$;
UPDATE agent_schema_version SET version = 11;

--- migration:down
DROP FUNCTION agent_clear_provider_state(text,uuid,uuid,bigint,uuid,uuid);
DROP FUNCTION agent_load_provider_state(text,uuid,uuid,text,text,text[]);
DROP FUNCTION agent_save_provider_state(text,uuid,uuid,bigint,uuid,uuid,uuid,text,text,text,text[],jsonb);
DROP TRIGGER agent_provider_reference_change ON agent_runs;
DROP FUNCTION agent_check_provider_reference();
ALTER TABLE agent_runs DROP CONSTRAINT provider_state_owner;
DROP TABLE agent_provider_states;
UPDATE agent_schema_version SET version = 10;

--- migration:end
