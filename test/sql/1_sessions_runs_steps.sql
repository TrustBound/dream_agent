-- Only run in the throwaway cluster created by scripts/check-storage.py.
CREATE ROLE fixture_writer NOSUPERUSER NOBYPASSRLS;
CREATE ROLE agent_runtime NOSUPERUSER NOBYPASSRLS;
GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON
  agent_sessions, agent_runs, agent_steps, agent_run_trees TO fixture_writer;
GRANT SELECT ON agent_runs, agent_sessions, agent_run_trees, agent_steps TO agent_runtime;

-- Stable UUIDv7-shaped identifiers for relational fixtures, with no UUID extension.
CREATE FUNCTION pg_temp.id(n integer) RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('01940000-0000-7000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;

CREATE FUNCTION pg_temp.verify(actual boolean, description text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF actual IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'Failed: %', description;
  END IF;
END
$$;

CREATE FUNCTION pg_temp.reject(statement text, expected_state text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE statement;
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE = expected_state THEN RETURN; END IF;
    RAISE;
  END;
  RAISE EXCEPTION 'Accepted invalid operation: %', statement;
END
$$;

-- The fixture makes driver, identity and version choices explicitly.
CREATE FUNCTION pg_temp.add_run(
  tenant text, session_number integer, run_number integer,
  root_number integer, parent_number integer, selected_driver text
) RETURNS void LANGUAGE sql AS $$
  INSERT INTO agent_runs (
    organization, session_id, id, agent_name, agent_ref, definition_version,
    run_version, root_run_id, parent_run_id, agent_path, agent_refs, depth,
    status, started_by, started_by_roles, limits, mode, driver
  ) VALUES (
    tenant, pg_temp.id(session_number), pg_temp.id(run_number), 'Helper',
    pg_temp.id(70), 'v1', pg_temp.id(71), pg_temp.id(root_number),
    pg_temp.id(parent_number), 'helper', ARRAY[pg_temp.id(70)],
    CASE WHEN parent_number IS NULL THEN 0 ELSE 1 END,
    'running', 'lee', ARRAY['member'], '{}', 'explicit', selected_driver
  )
$$;

SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[1],
                      'installed schema version');
SELECT pg_temp.reject('INSERT INTO agent_schema_version VALUES (2)', '23505');
SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
INSERT INTO agent_sessions (id, organization, created_by, input_order) VALUES
  (pg_temp.id(1), 'red', 'lee', 'shared'),
  (pg_temp.id(2), 'red', 'lee', 'per_source');
INSERT INTO agent_run_trees (organization, root_run_id, generation)
  VALUES ('red', pg_temp.id(10), 1), ('red', pg_temp.id(12), 1);
SELECT pg_temp.add_run('red', 1, 10, 10, NULL, 'manual');
SELECT pg_temp.add_run('red', 1, 11, 10, 10, 'automatic');
SELECT pg_temp.add_run('red', 2, 12, 12, NULL, 'automatic');

-- Deliberately interleave runs and insert out of sequence.
INSERT INTO agent_steps (
  organization, session_id, sequence, run_id, definition_version,
  kind, state, call_id, workflow_key, payload_ref, started_at
) VALUES
  ('red', pg_temp.id(1), 2, pg_temp.id(11), 'v1', 'tool_call', 'started',
   'provider-id', 'lookup', pg_temp.id(100), '2026-12-01 10:00:00+00'),
  ('red', pg_temp.id(1), 1, pg_temp.id(10), 'v1', 'model_call', 'started',
   NULL, NULL, NULL, '2026-12-01 09:59:00+00');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'blue';
INSERT INTO agent_sessions (id, organization, created_by, input_order)
  VALUES (pg_temp.id(3), 'blue', 'kim', 'shared');
INSERT INTO agent_run_trees (organization, root_run_id, generation)
  VALUES ('blue', pg_temp.id(20), 1);
SELECT pg_temp.add_run('blue', 3, 20, 20, NULL, 'manual');
INSERT INTO agent_steps (organization, session_id, sequence, run_id,
                         definition_version, kind, state, finished_at)
  VALUES ('blue', pg_temp.id(3), 1, pg_temp.id(20), 'v1', 'notice', 'finished', now());

-- Intentionally omit a tenant filter to exercise the database policy itself.
DO $test$
BEGIN
  PERFORM pg_temp.verify((SELECT array_agg(id) FROM agent_sessions) = ARRAY[pg_temp.id(3)], 'session isolation');
  PERFORM pg_temp.verify((SELECT array_agg(id) FROM agent_runs) = ARRAY[pg_temp.id(20)], 'run isolation');
  PERFORM pg_temp.verify((SELECT array_agg(root_run_id) FROM agent_run_trees) = ARRAY[pg_temp.id(20)], 'tree isolation');
  PERFORM pg_temp.verify((SELECT array_agg(run_id) FROM agent_steps) = ARRAY[pg_temp.id(20)], 'journal isolation');
  UPDATE agent_runs SET status = 'finished' WHERE id = pg_temp.id(10);
  PERFORM pg_temp.verify(NOT FOUND, 'foreign mutation');
  PERFORM pg_temp.reject($q$UPDATE agent_runs SET organization = 'red'$q$, '42501');
  PERFORM pg_temp.reject($q$INSERT INTO agent_sessions
    (id, organization, created_by, input_order, forked_from)
    VALUES (pg_temp.id(4), 'blue', 'kim', 'shared', pg_temp.id(1))$q$, '23503');
  PERFORM pg_temp.reject($q$SELECT pg_temp.add_run('blue', 1, 21, 20, 20, 'manual')$q$, '23503');
  PERFORM pg_temp.reject($q$SELECT pg_temp.add_run('blue', 3, 21, 10, 10, 'manual')$q$, '23503');
  PERFORM pg_temp.reject($q$INSERT INTO agent_steps
    (organization, session_id, sequence, run_id, definition_version, kind, state)
    VALUES ('blue', pg_temp.id(1), 3, pg_temp.id(10), 'v1', 'notice', 'started')$q$, '23503');
END
$test$;
COMMIT;

-- Reuse the connection. A scope flag alone cannot elevate a user.
BEGIN;
SET LOCAL dream_agent.scope = 'runtime';
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_runs), 'no tenant or privileged identity');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
DO $test$
BEGIN
  PERFORM pg_temp.verify((SELECT
    s.input_order = 'shared' AND r.driver = 'manual' AND r.status = 'running'
    AND r.agent_ref = pg_temp.id(70) AND r.agent_refs = ARRAY[pg_temp.id(70)]
    AND r.run_version = pg_temp.id(71) AND r.definition_version = 'v1'
    FROM agent_sessions s JOIN agent_runs r ON (s.organization, s.id) = (r.organization, r.session_id)
    WHERE r.organization = 'red' AND r.id = pg_temp.id(10)), 'round trip scoped run');
  PERFORM pg_temp.verify((SELECT array_agg(kind ORDER BY sequence)
    FROM agent_steps WHERE organization = 'red' AND session_id = pg_temp.id(1))
    = ARRAY['model_call', 'tool_call'], 'session order across runs');
  PERFORM pg_temp.reject($q$SELECT pg_temp.add_run('red', 1, 13, 10, 12, 'manual')$q$, '23503');
  PERFORM pg_temp.reject($q$SELECT pg_temp.add_run('red', 1, 13, 10, NULL, 'manual')$q$, '23514');
  PERFORM pg_temp.reject($q$SELECT pg_temp.add_run('red', 1, 13, 10, 13, 'manual')$q$, '23514');
  PERFORM pg_temp.reject($q$SELECT pg_temp.add_run('red', 1, 13, 10, 10, 'unknown')$q$, '23514');
  PERFORM pg_temp.reject($q$UPDATE agent_runs SET driver = NULL WHERE id = pg_temp.id(10)$q$, '23502');
  PERFORM pg_temp.reject($q$INSERT INTO agent_steps
    (organization, session_id, sequence, run_id, definition_version, kind, state)
    VALUES ('red', pg_temp.id(2), 3, pg_temp.id(10), 'v1', 'notice', 'started')$q$, '23503');
  PERFORM pg_temp.reject($q$INSERT INTO agent_steps
    (organization, session_id, sequence, run_id, definition_version, kind, state)
    VALUES ('red', pg_temp.id(1), 1, pg_temp.id(11), 'v1', 'notice', 'started')$q$, '23505');
  PERFORM pg_temp.reject($q$INSERT INTO agent_steps
    (organization, session_id, sequence, run_id, definition_version, kind, state, workflow_key)
    VALUES ('red', pg_temp.id(1), 3, pg_temp.id(11), 'v1', 'workflow_step', 'started', 'lookup')$q$, '23505');
  PERFORM pg_temp.reject($q$INSERT INTO agent_steps
    (organization, session_id, sequence, run_id, definition_version, kind, state)
    VALUES ('red', pg_temp.id(1), 3, pg_temp.id(11), 'v1', 'notice', 'finished')$q$, '23514');

  -- A valid finish cannot be used to amend any original fact.
  PERFORM pg_temp.reject($q$UPDATE agent_steps SET state = 'finished', finished_at = now(),
    payload_ref = NULL WHERE sequence = 2$q$, '23514');
  PERFORM pg_temp.reject($q$UPDATE agent_steps SET state = 'finished', finished_at = now(),
    call_id = 'other' WHERE sequence = 2$q$, '23514');
  PERFORM pg_temp.reject($q$UPDATE agent_steps SET state = 'finished', finished_at = now(),
    definition_version = 'v2' WHERE sequence = 2$q$, '23514');
  PERFORM pg_temp.reject($q$UPDATE agent_steps SET state = 'finished', finished_at = now(),
    started_at = now() WHERE sequence = 2$q$, '23514');
  PERFORM pg_temp.reject($q$UPDATE agent_steps SET result_ref = pg_temp.id(101) WHERE sequence = 2$q$, '23514');
  PERFORM pg_temp.reject($q$DELETE FROM agent_steps WHERE sequence = 1$q$, '23514');
  PERFORM pg_temp.reject('TRUNCATE agent_steps', '23514');
END
$test$;
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
UPDATE agent_steps SET state = 'finished', finished_at = '2026-12-01 10:01:00+00',
  result_ref = pg_temp.id(101)
  WHERE organization = 'red' AND session_id = pg_temp.id(1) AND sequence = 2;
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
DO $test$
BEGIN
  PERFORM pg_temp.verify((SELECT
    state = 'finished' AND started_at = '2026-12-01 10:00:00+00'
    AND finished_at = '2026-12-01 10:01:00+00' AND run_id = pg_temp.id(11)
    AND call_id = 'provider-id' AND workflow_key = 'lookup' AND definition_version = 'v1'
    AND payload_ref = pg_temp.id(100) AND result_ref = pg_temp.id(101)
    FROM agent_steps WHERE organization = 'red' AND session_id = pg_temp.id(1) AND sequence = 2),
    'finish keeps start facts and independent result');
  PERFORM pg_temp.reject($q$UPDATE agent_steps SET finished_at = now() WHERE sequence = 2$q$, '23514');
  PERFORM pg_temp.reject($q$DELETE FROM agent_steps WHERE sequence = 2$q$, '23514');
  PERFORM pg_temp.reject($q$UPDATE agent_steps SET state = 'started', finished_at = NULL,
    result_ref = NULL WHERE sequence = 2$q$, '23514');
END
$test$;
SET CONSTRAINTS ALL IMMEDIATE;
SELECT pg_temp.reject($q$INSERT INTO agent_run_trees (organization, root_run_id, generation)
  VALUES ('red', pg_temp.id(11), 1)$q$, '23503');
COMMIT;

SET ROLE agent_runtime;
BEGIN;
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_runs), 'runtime without scope');
SET LOCAL dream_agent.scope = 'runtime';
SELECT pg_temp.verify((SELECT array_agg(id ORDER BY id) FROM agent_runs)
  = ARRAY[pg_temp.id(10), pg_temp.id(11), pg_temp.id(12), pg_temp.id(20)], 'explicit runtime scope');
COMMIT;
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_runs), 'runtime scope cleared after commit');
SET ROLE fixture_migrator;
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_runs), 'owner also needs authorized scope');
BEGIN;
SET LOCAL dream_agent.organization = 'blue';
SELECT pg_temp.verify((SELECT array_agg(id) FROM agent_runs) = ARRAY[pg_temp.id(20)],
                      'owner subject to tenant policy');
ROLLBACK;
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_runs), 'scope cleared on rollback');
RESET ROLE;
\echo 'Verified scoped relationships, ordered steps, immutable facts, one finish and role reuse'
