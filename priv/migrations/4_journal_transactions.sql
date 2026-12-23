--- migration:up
-- The journal has two commit boundaries. A caller cannot finalize a start
-- made in its own transaction, even from a different savepoint.
ALTER TABLE agent_steps ADD COLUMN start_transaction xid8;
ALTER TABLE agent_steps ALTER COLUMN start_transaction SET DEFAULT pg_current_xact_id();

CREATE TABLE agent_wakeups (
  organization text NOT NULL,
  trigger_id uuid NOT NULL,
  target_id uuid NOT NULL,
  root_run_id uuid,
  cause text NOT NULL,
  disposition text NOT NULL,
  claimed_generation bigint,
  accepted_at timestamptz NOT NULL,
  PRIMARY KEY (organization, trigger_id, target_id),
  FOREIGN KEY (organization, root_run_id) REFERENCES agent_run_trees
);

ALTER TABLE agent_wakeups ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_wakeups FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_wakeups
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

-- The run, session, definition and tree come from one locked record.
-- Invoker rights preserve the same grants and row policies as direct SQL.
CREATE FUNCTION agent_lock_worker(
  tenant text, run_key uuid, worker uuid, claim bigint
) RETURNS agent_runs LANGUAGE plpgsql AS $body$
DECLARE
  selected agent_runs;
  ownership agent_run_trees;
BEGIN
  SELECT t.* INTO ownership FROM agent_run_trees t
    JOIN agent_runs r ON r.organization = t.organization AND r.root_run_id = t.root_run_id
    WHERE t.organization = tenant AND r.id = run_key FOR UPDATE OF t;
  SELECT * INTO selected FROM agent_runs
    WHERE organization = tenant AND id = run_key AND root_run_id = ownership.root_run_id FOR UPDATE;
  IF NOT FOUND OR worker IS NULL OR ownership.owner IS DISTINCT FROM worker
     OR ownership.generation IS DISTINCT FROM claim
     OR ownership.lease_until IS NULL OR ownership.lease_until <= clock_timestamp() THEN
    RAISE EXCEPTION 'No current ownership of the run tree' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF selected.status = 'finished' THEN
    RAISE EXCEPTION 'The run has finished' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  RETURN selected;
END
$body$;

-- Dispatch only after receiving the commit acknowledgement. The transaction
-- can also reserve exposure and record authorization before dispatch.
CREATE TYPE agent_billable_dispatch AS (attempt_id uuid, provider text, model text);

CREATE FUNCTION agent_start_step(
  tenant text, run_key uuid, worker uuid, claim bigint,
  step_kind text, provider_call text, workflow_identity text, body_ref uuid,
  dispatches agent_billable_dispatch[]
) RETURNS agent_steps LANGUAGE plpgsql AS $body$
DECLARE
  selected agent_runs;
  step agent_steps;
  next_position bigint;
BEGIN
  selected := agent_lock_worker(tenant, run_key, worker, claim);
  PERFORM 1 FROM agent_sessions
    WHERE organization = tenant AND id = selected.session_id FOR UPDATE;
  SELECT coalesce(max(sequence), 0) + 1 INTO next_position FROM agent_steps
    WHERE organization = tenant AND session_id = selected.session_id;
  INSERT INTO agent_steps
    (organization, session_id, sequence, run_id, definition_version, kind, state,
     call_id, workflow_key, payload_ref, started_at)
    VALUES (tenant, selected.session_id, next_position, run_key, selected.definition_version,
            step_kind, 'started', provider_call, workflow_identity, body_ref, clock_timestamp())
    RETURNING * INTO step;
  INSERT INTO agent_billable_attempts
    (organization, attempt_id, run_id, session_id, sequence, provider, model, started_at)
    SELECT tenant, d.attempt_id, run_key, step.session_id, step.sequence, d.provider, d.model,
           step.started_at FROM unnest(dispatches) d;
  RETURN step;
END
$body$;

-- The caller supplies only facts it owns. Scope, model, source step and
-- ordering are derived from durable records in the same transaction.
CREATE TYPE agent_charge AS (
  id uuid, attempt_id uuid, provider_message_id text, input_tokens bigint, output_tokens bigint,
  cache_write_tokens bigint, cache_read_tokens bigint, requests integer, tool_uses integer,
  cost_microdollars bigint, price_version text, converted_amount bigint,
  conversion_unit text, conversion_version text
);
CREATE TYPE agent_audit_fact AS (
  id uuid, actor text, authority_agent_ref uuid, agent_refs uuid[],
  event text, target text, outcome text, detail_ref uuid
);
CREATE TYPE agent_feed_fact AS (
  feed_id uuid, event_id uuid, event text, visibility text,
  payload_ref uuid, provenance_ref uuid
);
CREATE TYPE agent_work_target AS (trigger_id uuid, target_id uuid, cause text);

CREATE FUNCTION agent_finish_step(
  tenant text, run_key uuid, worker uuid, claim bigint, step_number bigint,
  result_body uuid, charges agent_charge[], facts agent_audit_fact[],
  events agent_feed_fact[], targets agent_work_target[]
) RETURNS agent_steps LANGUAGE plpgsql AS $body$
DECLARE
  selected agent_runs;
  step agent_steps;
  entry agent_feed_fact;
  next_position bigint;
  charge_count bigint;
BEGIN
  selected := agent_lock_worker(tenant, run_key, worker, claim);
  UPDATE agent_steps SET state = 'finished', finished_at = clock_timestamp(), result_ref = result_body
    WHERE organization = tenant AND session_id = selected.session_id AND run_id = run_key
      AND sequence = step_number AND state = 'started'
      AND start_transaction IS DISTINCT FROM pg_current_xact_id()
    RETURNING * INTO step;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No committed unfinished step belongs to this run'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;

  INSERT INTO agent_usage (id, organization, run_id, root_run_id, session_id, sequence,
    provider, model, attempt_id, provider_message_id, input_tokens, output_tokens,
    cache_write_tokens, cache_read_tokens, requests, tool_uses, cost_microdollars, price_version,
    converted_amount, conversion_unit, conversion_version, at)
    SELECT c.id, tenant, run_key, selected.root_run_id, step.session_id, step.sequence,
      a.provider, a.model, c.attempt_id, c.provider_message_id, c.input_tokens, c.output_tokens,
      c.cache_write_tokens, c.cache_read_tokens, c.requests, c.tool_uses, c.cost_microdollars,
      c.price_version, c.converted_amount, c.conversion_unit, c.conversion_version, step.finished_at
    FROM unnest(charges) c JOIN agent_billable_attempts a
      ON a.organization = tenant AND a.attempt_id = c.attempt_id AND a.run_id = run_key
      AND a.session_id = step.session_id AND a.sequence = step.sequence;
  GET DIAGNOSTICS charge_count = ROW_COUNT;
  IF charge_count <> cardinality(charges) THEN
    RAISE EXCEPTION 'A charge has no matching attempt on this step' USING ERRCODE = 'foreign_key_violation';
  END IF;

  INSERT INTO agent_audit (organization, id, run_id, actor, authority_agent_ref, agent_refs,
                           event, target, outcome, detail_ref, at)
    SELECT tenant, f.id, run_key, f.actor, f.authority_agent_ref, f.agent_refs,
           f.event, f.target, f.outcome, f.detail_ref, step.finished_at
    FROM unnest(facts) f;

  FOR entry IN SELECT * FROM unnest(events) LOOP
    PERFORM 1 FROM agent_feeds WHERE organization = tenant AND id = entry.feed_id
      AND root_run_id = selected.root_run_id FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'The feed does not belong to this tree' USING ERRCODE = 'foreign_key_violation';
    END IF;
    SELECT coalesce(max(position), 0) + 1 INTO next_position FROM agent_feed_entries
      WHERE organization = tenant AND feed_id = entry.feed_id;
    INSERT INTO agent_feed_entries
      (organization, feed_id, position, event_id, root_run_id, run_id, session_id,
       step_sequence, event, visibility, payload_ref, provenance_ref, at)
      VALUES (tenant, entry.feed_id, next_position, entry.event_id, selected.root_run_id,
              run_key, step.session_id, step_number, entry.event, entry.visibility,
              entry.payload_ref, entry.provenance_ref, step.finished_at);
  END LOOP;

  INSERT INTO agent_wakeups
    (organization, trigger_id, target_id, root_run_id, cause, disposition, accepted_at)
    SELECT tenant, w.trigger_id, w.target_id, selected.root_run_id, w.cause, 'ready', step.finished_at
    FROM unnest(targets) w;
  RETURN step;
END
$body$;

UPDATE agent_schema_version SET version = 4;

--- migration:down
DROP FUNCTION agent_finish_step(text, uuid, uuid, bigint, bigint, uuid, agent_charge[],
                                agent_audit_fact[], agent_feed_fact[], agent_work_target[]);
DROP FUNCTION agent_start_step(text, uuid, uuid, bigint, text, text, text, uuid,
                               agent_billable_dispatch[]);
DROP FUNCTION agent_lock_worker(text, uuid, uuid, bigint);
DROP TYPE agent_charge, agent_audit_fact, agent_feed_fact, agent_work_target, agent_billable_dispatch;
DROP TABLE agent_wakeups;
ALTER TABLE agent_steps DROP COLUMN start_transaction;
UPDATE agent_schema_version SET version = 3;

--- migration:end
