--- migration:up
-- Keep the worker claim on each item from collection to flush. A takeover
-- must invalidate a queued item even if the new owner has the same UUID.
CREATE TYPE agent_batch_start AS (
  organization text, run_id uuid, worker uuid, generation bigint,
  kind text, call_id text, workflow_key text, payload_ref uuid,
  dispatches agent_billable_dispatch[]
);
CREATE TYPE agent_batch_finish AS (
  organization text, run_id uuid, worker uuid, generation bigint,
  sequence bigint, result_ref uuid, charges agent_charge[], facts agent_audit_fact[],
  events agent_feed_fact[], targets agent_work_target[]
);

-- Use the same tree and run checks as single writes. Lock in tree order
-- even when a second writer received the work in the opposite order.
-- The left join retains missing or invisible requests for rejection.
CREATE FUNCTION agent_lock_batch(starts agent_batch_start[], finishes agent_batch_finish[])
RETURNS void LANGUAGE plpgsql AS $body$
DECLARE
  item record;
BEGIN
  FOR item IN
    WITH claims AS (
      SELECT organization, run_id, worker, generation FROM unnest(starts)
      UNION
      SELECT organization, run_id, worker, generation FROM unnest(finishes)
    )
    SELECT c.* FROM claims c LEFT JOIN agent_runs r
      ON r.organization = c.organization AND r.id = c.run_id
      ORDER BY c.organization, r.root_run_id, c.run_id
  LOOP
    PERFORM agent_lock_worker(item.organization, item.run_id, item.worker, item.generation);
  END LOOP;
END
$body$;

-- Caller-owned transaction. Each result array follows its input order.
-- All rows remain provisional until the caller receives COMMIT.
CREATE FUNCTION agent_flush_journal(
  starts agent_batch_start[], finishes agent_batch_finish[],
  OUT started agent_steps[], OUT finished agent_steps[]
) LANGUAGE plpgsql AS $body$
DECLARE
  charge_count bigint;
BEGIN
  IF starts IS NULL OR finishes IS NULL
     OR EXISTS (SELECT FROM unnest(starts) WHERE dispatches IS NULL)
     OR EXISTS (SELECT FROM unnest(finishes)
                WHERE charges IS NULL OR facts IS NULL OR events IS NULL OR targets IS NULL) THEN
    RAISE EXCEPTION 'Journal writes require explicit arrays of facts' USING ERRCODE = 'null_value_not_allowed';
  END IF;
  PERFORM agent_lock_batch(starts, finishes);

  -- Allocate positions only after taking every affected session lock.
  PERFORM 1 FROM agent_sessions s
    WHERE (s.organization, s.id) IN (
      SELECT r.organization, r.session_id FROM unnest(starts) b JOIN agent_runs r
        ON r.organization = b.organization AND r.id = b.run_id
    ) ORDER BY s.organization, s.id FOR UPDATE;

  WITH queued AS (
    SELECT b.*, r.session_id, r.definition_version
    FROM unnest(starts) WITH ORDINALITY b JOIN agent_runs r
      ON r.organization = b.organization AND r.id = b.run_id
  ), positions AS (
    SELECT k.*, coalesce((SELECT max(j.sequence) FROM agent_steps j
      WHERE j.organization = k.organization AND j.session_id = k.session_id), 0) AS previous
    FROM (SELECT DISTINCT organization, session_id FROM queued) k
  ), numbered AS (
    SELECT q.*, p.previous + row_number() OVER (
      PARTITION BY q.organization, q.session_id ORDER BY q.ordinality
    ) AS sequence
    FROM queued q JOIN positions p USING (organization, session_id)
  ), written AS (
    INSERT INTO agent_steps AS j
      (organization, session_id, sequence, run_id, definition_version, kind, state,
       call_id, workflow_key, payload_ref, started_at)
    SELECT organization, session_id, sequence, run_id, definition_version, kind, 'started',
           call_id, workflow_key, payload_ref, clock_timestamp()
    FROM numbered
    RETURNING j.*
  )
  SELECT ARRAY(SELECT w::agent_steps FROM written w JOIN numbered n
    USING (organization, session_id, sequence, run_id) ORDER BY n.ordinality)
  INTO started;
  IF cardinality(started) <> cardinality(starts) THEN
    RAISE EXCEPTION 'A batch start was not recorded' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;

  INSERT INTO agent_billable_attempts
    (organization, attempt_id, run_id, session_id, sequence, provider, model, started_at)
    SELECT s.organization, d.attempt_id, s.run_id, s.session_id, s.sequence,
           d.provider, d.model, s.started_at
    FROM unnest(starts) WITH ORDINALITY b JOIN unnest(started) WITH ORDINALITY s USING (ordinality)
    CROSS JOIN LATERAL unnest(b.dispatches) d;

  -- Compare row count too. UPDATE can touch a row only once even if
  -- two finish requests name it. Reject the entire batch in that case.
  WITH changed AS (
    UPDATE agent_steps j SET state = 'finished', result_ref = b.result_ref,
      finished_at = clock_timestamp()
    FROM unnest(finishes) WITH ORDINALITY b JOIN agent_runs r
      ON r.organization = b.organization AND r.id = b.run_id
    WHERE j.organization = b.organization AND j.run_id = b.run_id
      AND j.session_id = r.session_id AND j.sequence = b.sequence
      AND j.state = 'started' AND j.start_transaction IS DISTINCT FROM pg_current_xact_id()
    RETURNING j AS step, b.ordinality
  )
  SELECT ARRAY(SELECT step FROM changed ORDER BY ordinality) INTO finished;
  IF cardinality(finished) <> cardinality(finishes) THEN
    RAISE EXCEPTION 'Each finish needs a distinct committed start on this run'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;

  INSERT INTO agent_usage (id, organization, run_id, root_run_id, session_id, sequence,
    provider, model, attempt_id, provider_message_id, input_tokens, output_tokens,
    cache_write_tokens, cache_read_tokens, requests, tool_uses, cost_microdollars, price_version,
    converted_amount, conversion_unit, conversion_version, at)
    SELECT c.id, s.organization, s.run_id, r.root_run_id, s.session_id, s.sequence,
      a.provider, a.model, c.attempt_id, c.provider_message_id, c.input_tokens, c.output_tokens,
      c.cache_write_tokens, c.cache_read_tokens, c.requests, c.tool_uses, c.cost_microdollars,
      c.price_version, c.converted_amount, c.conversion_unit, c.conversion_version, s.finished_at
    FROM unnest(finishes) WITH ORDINALITY b JOIN unnest(finished) WITH ORDINALITY s USING (ordinality)
    CROSS JOIN LATERAL unnest(b.charges) c
    JOIN agent_runs r ON r.organization = s.organization AND r.id = s.run_id
    JOIN agent_billable_attempts a ON a.organization = s.organization AND a.run_id = s.run_id
      AND a.session_id = s.session_id AND a.sequence = s.sequence AND a.attempt_id = c.attempt_id;
  GET DIAGNOSTICS charge_count = ROW_COUNT;
  IF charge_count <> coalesce((SELECT sum(cardinality(charges)) FROM unnest(finishes)), 0) THEN
    RAISE EXCEPTION 'A batch charge has no matching attempt on this step'
      USING ERRCODE = 'foreign_key_violation';
  END IF;

  INSERT INTO agent_audit (organization, id, run_id, actor, authority_agent_ref, agent_refs,
                           event, target, outcome, detail_ref, at)
    SELECT s.organization, f.id, s.run_id, f.actor, f.authority_agent_ref, f.agent_refs,
           f.event, f.target, f.outcome, f.detail_ref, s.finished_at
    FROM unnest(finishes) WITH ORDINALITY b JOIN unnest(finished) WITH ORDINALITY s USING (ordinality)
    CROSS JOIN LATERAL unnest(b.facts) f;

  PERFORM 1 FROM agent_feeds f
    WHERE (f.organization, f.id) IN (
      SELECT b.organization, e.feed_id FROM unnest(finishes) b CROSS JOIN LATERAL unnest(b.events) e
    ) ORDER BY f.organization, f.id FOR UPDATE;
  -- The composite foreign key checks that the feed belongs to the actual
  -- run tree. Never filter out an unknown feed and lose a supplied event.
  WITH events AS (
    SELECT s.organization, s.run_id, r.root_run_id, s.session_id, s.sequence, s.finished_at,
           e.*, b.ordinality AS request_order
    FROM unnest(finishes) WITH ORDINALITY b JOIN unnest(finished) WITH ORDINALITY s USING (ordinality)
    JOIN agent_runs r ON r.organization = s.organization AND r.id = s.run_id
    CROSS JOIN LATERAL unnest(b.events) WITH ORDINALITY e
  ), positions AS (
    SELECT k.*, coalesce((SELECT max(j.position) FROM agent_feed_entries j
      WHERE j.organization = k.organization AND j.feed_id = k.feed_id), 0) AS previous
    FROM (SELECT DISTINCT organization, feed_id FROM events) k
  )
  INSERT INTO agent_feed_entries
    (organization, feed_id, position, event_id, root_run_id, run_id, session_id,
     step_sequence, event, visibility, payload_ref, provenance_ref, at)
    SELECT e.organization, e.feed_id, p.previous + row_number() OVER (
      PARTITION BY e.organization, e.feed_id ORDER BY e.request_order, e.ordinality
    ), e.event_id, e.root_run_id, e.run_id, e.session_id, e.sequence,
      e.event, e.visibility, e.payload_ref, e.provenance_ref, e.finished_at
    FROM events e LEFT JOIN positions p USING (organization, feed_id);

  INSERT INTO agent_wakeups
    (organization, trigger_id, target_id, root_run_id, cause, disposition, accepted_at)
    SELECT s.organization, w.trigger_id, w.target_id, r.root_run_id, w.cause, 'ready', s.finished_at
    FROM unnest(finishes) WITH ORDINALITY b JOIN unnest(finished) WITH ORDINALITY s USING (ordinality)
    JOIN agent_runs r ON r.organization = s.organization AND r.id = s.run_id
    CROSS JOIN LATERAL unnest(b.targets) w;

  -- The lease might have expired while a later lock was being acquired.
  PERFORM agent_lock_batch(starts, finishes);
END
$body$;

-- The standalone runtime entry point acknowledges only committed batches.
-- Invoker privileges and the existing role check still govern all access.
CREATE PROCEDURE agent_commit_journal(
  IN starts agent_batch_start[], IN finishes agent_batch_finish[],
  OUT started agent_steps[], OUT finished agent_steps[]
) LANGUAGE plpgsql AS $body$
BEGIN
  IF current_user = 'agent_runtime' THEN
    SET LOCAL dream_agent.scope = 'runtime';
  END IF;
  SELECT b.started, b.finished INTO started, finished FROM agent_flush_journal(starts, finishes) b;
  COMMIT;
END
$body$;

UPDATE agent_schema_version SET version = 10;

--- migration:down
DROP PROCEDURE agent_commit_journal(agent_batch_start[], agent_batch_finish[]);
DROP FUNCTION agent_flush_journal(agent_batch_start[], agent_batch_finish[]);
DROP FUNCTION agent_lock_batch(agent_batch_start[], agent_batch_finish[]);
DROP TYPE agent_batch_finish, agent_batch_start;
UPDATE agent_schema_version SET version = 9;

--- migration:end
