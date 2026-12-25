-- Use a single backend throughout. Give both trees the same owner and
-- generation so that a successful lease check cannot mask a tenant error.
SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'blue';
UPDATE agent_run_trees SET owner = pg_temp.id(401), generation = 2, lease_until = 'infinity'
  WHERE organization = 'blue' AND root_run_id = pg_temp.id(20);
SELECT pg_temp.verify(sequence = 2 AND organization = 'blue', 'local writer on reused connection')
FROM agent_start_step('blue',pg_temp.id(20),pg_temp.id(401),2,
                      'notice',NULL,NULL,pg_temp.id(710),'{}');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SET LOCAL dream_agent.scope = 'runtime';
SELECT pg_temp.verify(NOT EXISTS (
  SELECT FROM agent_load_history('blue',pg_temp.id(3),ARRAY[pg_temp.id(20)])),
  'scope flag does not elevate a user');
SELECT pg_temp.reject($q$SELECT agent_finish_step('blue',pg_temp.id(20),pg_temp.id(401),2,
  2,pg_temp.id(711),'{}','{}','{}','{}')$q$, '55000');
SELECT pg_temp.reject($q$SELECT agent_fork_session('blue',pg_temp.id(3),2,
  pg_temp.id(700),'kim',ARRAY[pg_temp.id(20)])$q$, 'P0002');
SELECT pg_temp.verify((SELECT source_session_id = pg_temp.id(1) AND source_sequence = 2
  FROM agent_load_history('red',pg_temp.id(600),ARRAY[pg_temp.id(11)])),
  'read a permitted source on the same connection');
COMMIT;

BEGIN;
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_fork_sources),
                      'no scope retained between transactions');
SET LOCAL dream_agent.organization = 'blue';
SELECT pg_temp.verify((SELECT state = 'started' AND payload_ref = pg_temp.id(710)
  FROM agent_load_history('blue',pg_temp.id(3),ARRAY[pg_temp.id(20)]) WHERE history_position = 2),
  'foreign finish did not modify the local journal');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_sessions WHERE id = pg_temp.id(700)),
                      'no foreign fork was persisted');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_fork_sources), 'no foreign prefix available');
COMMIT;
RESET ROLE;

-- Internal scheduling queries can see both organizations. Supplying a
-- different tenant must still fail even when row security permits the row.
BEGIN;
GRANT SELECT, INSERT, UPDATE ON agent_sessions, agent_steps, agent_run_trees, agent_runs,
  agent_fork_sources, agent_fork_edits, agent_billable_attempts, agent_audit, agent_usage, agent_feeds,
  agent_feed_entries, agent_wakeups TO agent_runtime;
SET LOCAL ROLE agent_runtime;
SET LOCAL dream_agent.scope = 'runtime';
SELECT pg_temp.verify((SELECT array_agg(DISTINCT organization ORDER BY organization)
  FROM agent_runs) = ARRAY['blue','listener-fixture','red'], 'trusted runtime sees all three organizations');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_load_history(
  'red',pg_temp.id(3),ARRAY[pg_temp.id(20)])), 'explicit local history predicate');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_load_history(
  'blue',pg_temp.id(600),ARRAY[pg_temp.id(10),pg_temp.id(11),pg_temp.id(602)])),
  'explicit fork origin predicate');
SELECT pg_temp.reject($q$SELECT agent_start_step('blue',pg_temp.id(11),pg_temp.id(401),2,
  'notice',NULL,NULL,NULL,'{}')$q$, '55000');
SELECT pg_temp.reject($q$SELECT agent_finish_step('red',pg_temp.id(20),pg_temp.id(401),2,
  2,pg_temp.id(711),'{}','{}','{}','{}')$q$, '55000');
SELECT pg_temp.reject($q$SELECT agent_fork_session('red',pg_temp.id(3),2,
  pg_temp.id(700),'kim',ARRAY[pg_temp.id(20)])$q$, 'P0002');
SELECT pg_temp.verify(state = 'finished' AND result_ref = pg_temp.id(711),
                      'correctly scoped runtime can still finish')
FROM agent_finish_step('blue',pg_temp.id(20),pg_temp.id(401),2,2,
                       pg_temp.id(711),'{}','{}','{}','{}');
SELECT pg_temp.verify(agent_fork_session('blue',pg_temp.id(3),2,pg_temp.id(700),'kim',
  ARRAY[pg_temp.id(20)]) = pg_temp.id(700), 'correctly scoped runtime can still fork');
SELECT pg_temp.verify((SELECT array_agg(history_position) FROM agent_load_history(
  'blue',pg_temp.id(700),ARRAY[pg_temp.id(20)])) = ARRAY[1,2]::bigint[],
  'permitted history after a refused read and mutation');
ROLLBACK;

BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_steps), 'runtime scope cleared after rollback');
COMMIT;
\echo 'Verified tenant-bound reads, forks and journal mutations through reused and privileged connections'
