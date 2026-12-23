GRANT SELECT, INSERT, UPDATE ON agent_wakeups TO fixture_writer;

SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[4],
                      'journal writer schema version');
RESET ROLE;

-- Reuse one result, changing the worker and its claim to model takeover.
CREATE FUNCTION pg_temp.finish_example(worker integer, claim bigint)
RETURNS agent_steps LANGUAGE sql AS $$
  SELECT * FROM agent_finish_step(
    'red', pg_temp.id(11), pg_temp.id(worker), claim, 3, pg_temp.id(404),
    ARRAY[ROW(pg_temp.id(405), pg_temp.id(402), 'new-response', 10, 2, 0, 0, 1, 0,
              1250, 'catalog', NULL, NULL, NULL)::agent_charge],
    ARRAY[ROW(pg_temp.id(406), 'helper', NULL, ARRAY[pg_temp.id(70)],
              'model.returned', 'example', 'ok', pg_temp.id(407))::agent_audit_fact],
    ARRAY[ROW(pg_temp.id(340), pg_temp.id(408), 'checked', 'public',
              pg_temp.id(409), pg_temp.id(410))::agent_feed_fact,
          ROW(pg_temp.id(340), pg_temp.id(411), 'usage', 'diagnostic',
              NULL, pg_temp.id(410))::agent_feed_fact],
    ARRAY[ROW(pg_temp.id(412), pg_temp.id(10), 'report')::agent_work_target,
          ROW(pg_temp.id(413), pg_temp.id(10), 'message')::agent_work_target]
  )
$$;

CREATE FUNCTION pg_temp.verify_unfinished() RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  PERFORM pg_temp.verify((SELECT state = 'started' AND finished_at IS NULL AND result_ref IS NULL
    FROM agent_steps WHERE organization = 'red' AND run_id = pg_temp.id(11) AND sequence = 3),
    'preserve the committed start');
  PERFORM pg_temp.verify(NOT EXISTS (SELECT FROM agent_usage WHERE id = pg_temp.id(405)), 'no charge');
  PERFORM pg_temp.verify(NOT EXISTS (SELECT FROM agent_audit WHERE id = pg_temp.id(406)), 'no audit');
  PERFORM pg_temp.verify(NOT EXISTS (SELECT FROM agent_feed_entries WHERE position > 2), 'no event');
  PERFORM pg_temp.verify(NOT EXISTS (SELECT FROM agent_wakeups), 'no wake-up');
END
$$;

SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.reject($q$SELECT agent_start_step('red', pg_temp.id(11), NULL, 1,
  'model_call', NULL, NULL, NULL, '{}')$q$, '55000');
UPDATE agent_run_trees SET owner = pg_temp.id(400), lease_until = '-infinity'
  WHERE organization = 'red' AND root_run_id = pg_temp.id(10);
SELECT pg_temp.reject($q$SELECT agent_start_step('red', pg_temp.id(11), pg_temp.id(400), 1,
  'model_call', NULL, NULL, NULL, '{}')$q$, '55000');
-- Fixed time sentinels are fixture data. The writer sets no lease duration.
UPDATE agent_run_trees SET lease_until = 'infinity'
  WHERE organization = 'red' AND root_run_id = pg_temp.id(10);
SELECT pg_temp.reject($q$SELECT agent_start_step('red', pg_temp.id(11), pg_temp.id(401), 1,
  'model_call', NULL, NULL, NULL, '{}')$q$, '55000');
SELECT pg_temp.reject($q$SELECT agent_start_step('red', pg_temp.id(11), pg_temp.id(400), 1,
  'model_call', NULL, NULL, NULL,
  ARRAY[ROW(pg_temp.id(300),'example','small')::agent_billable_dispatch])$q$, '23505');

SELECT pg_temp.verify(sequence = 3 AND run_id = pg_temp.id(11) AND session_id = pg_temp.id(1)
  AND state = 'started' AND definition_version = 'v1' AND call_id = 'request'
  AND payload_ref = pg_temp.id(403), 'derive run, definition and next session position')
FROM agent_start_step('red', pg_temp.id(11), pg_temp.id(400), 1, 'model_call', 'request',
    NULL, pg_temp.id(403), ARRAY[ROW(pg_temp.id(402),'example','small')::agent_billable_dispatch]);
SELECT pg_temp.reject('SELECT pg_temp.finish_example(400, 1)', '55000');
COMMIT;

-- The committed dispatch survives an unrelated owner change.
BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT sequence = 3 AND run_id = pg_temp.id(11) AND model = 'small'
  FROM agent_billable_attempts WHERE organization = 'red' AND attempt_id = pg_temp.id(402)),
  'dispatch independent of a response');
UPDATE agent_run_trees SET generation = 2, owner = pg_temp.id(401)
  WHERE organization = 'red' AND root_run_id = pg_temp.id(10);
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.reject('SELECT pg_temp.finish_example(400, 1)', '55000');
SELECT pg_temp.reject('SELECT pg_temp.finish_example(401, 1)', '55000');
SELECT pg_temp.reject('SELECT pg_temp.finish_example(400, 2)', '55000');
SELECT pg_temp.reject($q$SELECT agent_finish_step(
  'red', pg_temp.id(10), pg_temp.id(401), 2, 3, NULL, '{}', '{}', '{}', '{}')$q$, '55000');
SELECT pg_temp.reject($q$SELECT agent_finish_step(
  'red', pg_temp.id(11), pg_temp.id(401), 2, 3, NULL,
  ARRAY[ROW(pg_temp.id(405),pg_temp.id(301),'wrong',10,2,0,0,1,0,1250,'catalog',
    NULL,NULL,NULL)::agent_charge], '{}', '{}', '{}')$q$, '23503');
SELECT pg_temp.reject($q$SELECT agent_finish_step(
  'red', pg_temp.id(11), pg_temp.id(401), 2, 3, NULL, '{}', '{}',
  ARRAY[ROW(pg_temp.id(499),pg_temp.id(408),'checked','public',NULL,NULL)::agent_feed_fact],
  '{}')$q$, '23503');
SELECT pg_temp.verify_unfinished();

-- Fail the final queue write, after the result, accounting and event writes.
INSERT INTO agent_wakeups (organization, trigger_id, target_id, root_run_id,
                           cause, disposition, accepted_at)
  VALUES ('red', pg_temp.id(413), pg_temp.id(10), pg_temp.id(10), 'message', 'ready', now());
SELECT pg_temp.reject('SELECT pg_temp.finish_example(401, 2)', '23505');
SELECT pg_temp.verify((SELECT array_agg(trigger_id) FROM agent_wakeups) = ARRAY[pg_temp.id(413)],
                      'keep the conflicting trigger only');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_feed_entries WHERE position > 2), 'late failure');
ROLLBACK;

-- Even a successful finish stays provisional until its outer transaction commits.
BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify_unfinished();
SELECT pg_temp.verify(state = 'finished', 'provisional result') FROM pg_temp.finish_example(401, 2);
ROLLBACK;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify_unfinished();
SELECT pg_temp.verify(state = 'finished' AND result_ref = pg_temp.id(404)
  AND payload_ref = pg_temp.id(403), 'finish under new owner') FROM pg_temp.finish_example(401, 2);
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.reject('SELECT pg_temp.finish_example(401, 2)', '55000');
SELECT pg_temp.verify((SELECT attempt_id = pg_temp.id(402) AND provider = 'example'
  AND model = 'small' AND cost_microdollars = 1250 AND sequence = 3
  FROM agent_usage WHERE organization = 'red' AND id = pg_temp.id(405)), 'committed charge');
SELECT pg_temp.verify((SELECT detail_ref = pg_temp.id(407) AND run_id = pg_temp.id(11)
  FROM agent_audit WHERE organization = 'red' AND id = pg_temp.id(406)), 'committed audit');
SELECT pg_temp.verify((SELECT array_agg(event_id ORDER BY position)
  FROM agent_feed_entries WHERE organization = 'red' AND feed_id = pg_temp.id(340)
  AND run_id = pg_temp.id(11) AND step_sequence = 3 AND position IN (3,4))
  = ARRAY[pg_temp.id(408),pg_temp.id(411)], 'no position lost on rollback');
SELECT pg_temp.verify((SELECT array_agg(trigger_id ORDER BY cause)
  FROM agent_wakeups WHERE organization = 'red' AND target_id = pg_temp.id(10)
  AND root_run_id = pg_temp.id(10) AND disposition = 'ready')
  = ARRAY[pg_temp.id(413),pg_temp.id(412)], 'retain distinct causes for the same target');
UPDATE agent_runs SET status = 'finished' WHERE organization = 'red' AND id = pg_temp.id(11);
SELECT pg_temp.reject($q$SELECT agent_start_step('red', pg_temp.id(11), pg_temp.id(401), 2,
  'model_call', NULL, NULL, NULL, '{}')$q$, '55000');
ROLLBACK;

BEGIN;
SET LOCAL dream_agent.organization = 'blue';
SELECT pg_temp.reject('SELECT pg_temp.finish_example(401, 2)', '55000');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_wakeups), 'no foreign work');
SELECT pg_temp.reject($q$SELECT agent_start_step('red', pg_temp.id(11), pg_temp.id(401), 2,
  'model_call', NULL, NULL, NULL, '{}')$q$, '55000');
COMMIT;
RESET ROLE;
\echo 'Verified separate journal commits, fenced takeover, scoped accounting and atomic wake-ups'
