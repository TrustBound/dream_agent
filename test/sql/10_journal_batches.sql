SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[10],
                      'journal batch schema version');
RESET ROLE;
GRANT SELECT, INSERT, UPDATE ON agent_sessions, agent_runs, agent_steps, agent_run_trees,
  agent_feeds, agent_feed_entries, agent_audit, agent_billable_attempts, agent_usage,
  agent_wakeups TO agent_runtime;

-- Dedicated fixtures keep other migration tests independent of this batch.
SET ROLE agent_runtime;
BEGIN;
SET LOCAL dream_agent.scope = 'runtime';
INSERT INTO agent_sessions (organization, id, created_by, input_order) VALUES
  ('red', pg_temp.id(3000), 'lee', 'shared'), ('blue', pg_temp.id(3001), 'sam', 'shared');
INSERT INTO agent_run_trees (organization, root_run_id, owner, generation, lease_until) VALUES
  ('red', pg_temp.id(3010), pg_temp.id(3031), 1, 'infinity'),
  ('blue', pg_temp.id(3020), pg_temp.id(3031), 1, 'infinity');
INSERT INTO agent_runs (organization, id, session_id, agent_ref, agent_name, definition_version,
  run_version, root_run_id, parent_run_id, depth, agent_path, agent_refs, status, started_by,
  started_by_roles, limits, mode, driver)
SELECT tenant, pg_temp.id(run_number), pg_temp.id(session_number), pg_temp.id(70),
  'batch', 'v1', pg_temp.id(71), pg_temp.id(tree), pg_temp.id(parent), depth,
  'batch', ARRAY[pg_temp.id(70)], 'running', 'writer', '{}', '{}', 'explicit', 'manual'
FROM (VALUES ('red',3010,3000,3010,NULL,0), ('red',3011,3000,3010,3010,1),
             ('blue',3020,3001,3020,NULL,0)) r(tenant,run_number,session_number,tree,parent,depth);
INSERT INTO agent_feeds (organization,id,root_run_id) VALUES
  ('red',pg_temp.id(3040),pg_temp.id(3010)),('blue',pg_temp.id(3040),pg_temp.id(3020));
COMMIT;

BEGIN;
SET LOCAL dream_agent.scope = 'runtime';
SELECT pg_temp.verify(cardinality(started) = 0 AND cardinality(finished) = 0,'empty flush')
FROM agent_flush_journal('{}','{}');
SELECT pg_temp.reject($q$SELECT agent_flush_journal(NULL,'{}')$q$,'22004');
SELECT pg_temp.reject($q$SELECT agent_flush_journal(
  ARRAY[pg_temp.batch_start('blue',3010,1,3100)],'{}')$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_flush_journal(
  ARRAY[pg_temp.batch_start('red',3010,1,3100)],
  ARRAY[pg_temp.batch_finish('red',3010,1,1,3100,3040)])$q$,'55000');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_steps
  WHERE session_id IN (pg_temp.id(3000),pg_temp.id(3001))), 'no start survived an invalid flush');
ROLLBACK;

-- A caller must not receive a standalone acknowledgement in an outer transaction.
BEGIN;
SELECT pg_temp.reject($q$CALL agent_commit_journal(
  ARRAY[pg_temp.batch_start('red',3010,1,3100)],'{}',NULL,NULL)$q$,'2D000');
ROLLBACK;

-- Real commit in a top-level call. Its receipts are in request order.
DO $test$
DECLARE
  starts agent_steps[];
  finishes agent_steps[];
BEGIN
  CALL agent_commit_journal(
    ARRAY[pg_temp.batch_start('red',3011,1,3100), pg_temp.batch_start('blue',3020,1,3101),
          pg_temp.batch_start('red',3010,1,3102)], '{}', starts, finishes);
  PERFORM pg_temp.verify(cardinality(starts) = 3 AND cardinality(finishes) = 0
    AND starts[1].run_id = pg_temp.id(3011) AND starts[1].sequence = 1
    AND starts[2].organization = 'blue' AND starts[2].sequence = 1
    AND starts[3].run_id = pg_temp.id(3010) AND starts[3].sequence = 2,
    'interleaved starts in their own session order');
  PERFORM pg_temp.verify(NOT EXISTS (SELECT FROM agent_steps), 'scope cleared on commit');
END
$test$;

SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
SET LOCAL dream_agent.scope = 'runtime';
SELECT pg_temp.verify((SELECT array_agg(run_id ORDER BY sequence) FROM agent_steps
  WHERE session_id IN (pg_temp.id(3000), pg_temp.id(3001)))
  = ARRAY[pg_temp.id(3011),pg_temp.id(3010)],'one tenant under row policies');
SELECT pg_temp.reject($q$SELECT agent_flush_journal(
  ARRAY[pg_temp.batch_start('red',3010,1,3103)],
  ARRAY[pg_temp.batch_finish('blue',3020,1,1,3101,3040)])$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_flush_journal('{}',
  ARRAY[pg_temp.batch_finish('red',3010,1,1,3100,3040)])$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_flush_journal('{}',
  ARRAY[pg_temp.batch_finish('red',3010,1,2,3102,3040),
        pg_temp.batch_finish('red',3010,1,2,3102,3040)])$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_flush_journal('{}',
  ARRAY[pg_temp.batch_finish('red',3010,1,2,3100,3040)])$q$,'23503');
SELECT pg_temp.reject($q$SELECT agent_flush_journal('{}',
  ARRAY[pg_temp.batch_finish('red',3010,1,2,3102,340)])$q$,'23503');
SELECT pg_temp.verify((SELECT array_agg(state ORDER BY sequence) FROM agent_steps
  WHERE session_id = pg_temp.id(3000)) = ARRAY['started','started'], 'no partial changes');
COMMIT;

-- Place a finish in the queue before takeover. The worker UUID is reused.
SET ROLE agent_runtime;
BEGIN;
SET LOCAL dream_agent.scope = 'runtime';
CREATE TEMP TABLE queued_finish AS SELECT pg_temp.batch_finish('blue',3020,1,1,3101,3040) AS item;
UPDATE agent_run_trees SET generation = 2 WHERE organization = 'blue' AND root_run_id = pg_temp.id(3020);
COMMIT;

BEGIN;
SET LOCAL dream_agent.scope = 'runtime';
SELECT pg_temp.reject($q$SELECT agent_flush_journal(
  ARRAY[pg_temp.batch_start('red',3010,1,3103)],
  ARRAY[pg_temp.batch_finish('red',3010,1,2,3102,3040),(SELECT item FROM queued_finish)])$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_flush_journal(
  ARRAY[pg_temp.batch_start('blue',3020,1,3103)],'{}')$q$,'55000');
UPDATE agent_run_trees SET lease_until = '-infinity'
  WHERE organization = 'blue' AND root_run_id = pg_temp.id(3020);
SELECT pg_temp.reject($q$SELECT agent_flush_journal('{}',
  ARRAY[pg_temp.batch_finish('blue',3020,2,1,3101,3040)])$q$,'55000');
ROLLBACK;

-- Expire a lease after the first check without relying on timing or sleeps.
-- Both the fixture trigger and all of its effects are transaction-local.
BEGIN;
SET LOCAL ROLE fixture_migrator;
CREATE FUNCTION pg_temp.expire_tree() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  UPDATE agent_run_trees SET lease_until = '-infinity'
    WHERE organization = NEW.organization AND root_run_id = NEW.root_run_id;
  RETURN NEW;
END
$$;
CREATE TRIGGER fixture_expire_tree AFTER INSERT ON agent_wakeups
  FOR EACH ROW EXECUTE FUNCTION pg_temp.expire_tree();
SET LOCAL ROLE agent_runtime;
SET LOCAL dream_agent.scope = 'runtime';
SELECT pg_temp.reject($q$SELECT agent_flush_journal(
  pg_temp.queued_starts(),pg_temp.queued_finishes())$q$, '55000');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_wakeups
  WHERE root_run_id IN (pg_temp.id(3010),pg_temp.id(3020))), 'late lease expiry rejects all work');
ROLLBACK;

-- Force a conflict on the last effect, after previous inserts and updates.
BEGIN;
SET LOCAL dream_agent.scope = 'runtime';
INSERT INTO agent_wakeups (organization, trigger_id, target_id, root_run_id,
  cause, disposition, accepted_at) VALUES
  ('blue',pg_temp.id(3801),pg_temp.id(3020),pg_temp.id(3020),'message','ready',now());
SELECT pg_temp.reject($q$SELECT agent_flush_journal(
  ARRAY[pg_temp.batch_start('red',3010,1,3103)],
  ARRAY[pg_temp.batch_finish('red',3010,1,2,3102,3040),
        pg_temp.batch_finish('blue',3020,2,1,3101,3040)])$q$,'23505');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_feed_entries WHERE feed_id = pg_temp.id(3040))
  AND NOT EXISTS (SELECT FROM agent_usage WHERE attempt_id = pg_temp.id(3102))
  AND NOT EXISTS (SELECT FROM agent_audit WHERE id = pg_temp.id(3502))
  AND NOT EXISTS (SELECT FROM agent_billable_attempts WHERE attempt_id = pg_temp.id(3103)),
  'every earlier effect rolled back');
ROLLBACK;
RESET ROLE;
\echo 'Verified scoped batch starts, generation changes, invalid finishes and atomic rejection'
