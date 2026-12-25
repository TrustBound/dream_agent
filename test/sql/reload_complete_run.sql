BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT status='running' AND run_version=pg_temp.id(36002)
  FROM agent_runs WHERE id=pg_temp.id(36000)) AND (SELECT count(*)=2 AND bool_and(state='started')
  FROM agent_steps WHERE run_id=pg_temp.id(36000))
  AND NOT EXISTS(SELECT FROM agent_usage WHERE run_id=pg_temp.id(36000))
  AND NOT EXISTS(SELECT FROM agent_feed_entries WHERE run_id=pg_temp.id(36000))
  AND NOT EXISTS(SELECT FROM agent_audit WHERE run_id=pg_temp.id(36000))
  AND NOT EXISTS(SELECT FROM agent_wakeups WHERE root_run_id=pg_temp.id(36000)),
  'stale buffer and terminal result leave no committed effects');
SELECT pg_temp.reject($q$SELECT agent_complete_run(pg_temp.batch_finish('red',36000,2,1,36100,36004),
  pg_temp.id(36002),pg_temp.id(36006))$q$,'55000');
SELECT agent_flush_journal('{}',ARRAY[pg_temp.batch_finish('red',36000,2,1,36100,36004)]);
SELECT agent_complete_run(ROW('red',pg_temp.id(36000),pg_temp.id(3031),2,2,pg_temp.id(36005),
  '{}','{}','{}','{}')::agent_batch_finish,pg_temp.id(36002),pg_temp.id(36006));
SELECT pg_temp.verify((SELECT r.status='finished' AND r.run_version=pg_temp.id(36006)
  AND r.outcome->>'status'='completed' AND r.outcome->>'output_ref'=pg_temp.id(36005)::text
  AND r.finished_at=s.finished_at AND s.state='finished' AND r.goal_ref IS NULL
  FROM agent_runs r JOIN agent_steps s ON s.organization=r.organization AND s.run_id=r.id
  WHERE r.id=pg_temp.id(36000) AND s.sequence=2)
  AND (SELECT count(*)=1 FROM agent_usage WHERE run_id=pg_temp.id(36000))
  AND (SELECT count(*)=2 FROM agent_feed_entries WHERE run_id=pg_temp.id(36000)),
  'replacement alone commits the usage, feed and execution outcome');
COMMIT;
\echo Verified takeover rejects buffered usage and completion and late expiry rolls back the run
