BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(agent_observe_run('red',pg_temp.id(42000),pg_temp.id(42002),
  'on_pause_or_finish')=pg_temp.id(42007) AND
  agent_observe_run('red',pg_temp.id(42000),pg_temp.id(42002),'on_finish')=pg_temp.id(42009)
  AND agent_observe_run('red',pg_temp.id(42000),pg_temp.id(42008),'on_pause_or_finish')=pg_temp.id(42009),
  'first committed pause and terminal observations survive reconnect');
SELECT pg_temp.verify((SELECT status='ready' AND run_version=pg_temp.id(42010)
  FROM agent_runs WHERE id=pg_temp.id(42000)) AND
  agent_observe_run('red',pg_temp.id(42000),pg_temp.id(42010),'on_finish') IS NULL,
  'new observation after explicit resume cannot inherit cancellation');
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(agent_observe_run('red',pg_temp.id(42000),pg_temp.id(42002),
  'on_pause_or_finish') IS NULL,'foreign wait history remains private');
COMMIT;
\echo Verified remote wait choices across rollback, rapid resume, missed signals and reconnect
