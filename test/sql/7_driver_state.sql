GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON agent_retired_run_versions TO fixture_writer;
SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[7],
                      'driver schema version');
SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT driver = 'manual' AND run_version = pg_temp.id(71)
  AND definition_version = 'v1' FROM agent_load_driver('red',pg_temp.id(10))),
  'manual driver on a run created before the upgrade');
SELECT pg_temp.verify((SELECT driver = 'automatic' AND run_version = pg_temp.id(71)
  FROM agent_load_driver('red',pg_temp.id(11))), 'automatic driver under the same lease');

SELECT pg_temp.reject($q$UPDATE agent_runs SET driver = 'automatic', run_version = pg_temp.id(801)
  WHERE organization = 'red' AND id = pg_temp.id(10)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_runs SET status = 'waiting'
  WHERE organization = 'red' AND id = pg_temp.id(10)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_runs SET turn = turn + 1
  WHERE organization = 'red' AND id = pg_temp.id(10)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_runs SET definition_version = 'v2'
  WHERE organization = 'red' AND id = pg_temp.id(10)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_runs SET run_version = NULL
  WHERE organization = 'red' AND id = pg_temp.id(10)$q$, '23502');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_retired_run_versions),
                      'failed updates preserve the current version');
UPDATE agent_runs SET status = 'waiting', run_version = pg_temp.id(801)
  WHERE organization = 'red' AND id = pg_temp.id(10);
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT driver = 'manual' AND status = 'waiting' AND run_version = pg_temp.id(801)
  FROM agent_load_driver('red',pg_temp.id(10))), 'driver survives a wait');
SELECT pg_temp.verify((SELECT generation = 2 AND owner = pg_temp.id(401)
  FROM agent_run_trees WHERE organization = 'red' AND root_run_id = pg_temp.id(10)),
  'run transition independent of ownership');
SELECT pg_temp.reject($q$UPDATE agent_runs SET status = 'running', run_version = pg_temp.id(71)
  WHERE organization = 'red' AND id = pg_temp.id(10)$q$, '23514');
SELECT pg_temp.reject('DELETE FROM agent_retired_run_versions', '23514');
SELECT pg_temp.reject('UPDATE agent_retired_run_versions SET run_version = pg_temp.id(805)', '23514');
SELECT pg_temp.reject('TRUNCATE agent_retired_run_versions', '23514');
UPDATE agent_runs SET status = 'running', run_version = pg_temp.id(802)
  WHERE organization = 'red' AND id = pg_temp.id(10);
ROLLBACK;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT run_version = pg_temp.id(801) AND status = 'waiting'
  FROM agent_load_driver('red',pg_temp.id(10))), 'rollback restores prior state');
UPDATE agent_runs SET status = 'running', run_version = pg_temp.id(802)
  WHERE organization = 'red' AND id = pg_temp.id(10);
UPDATE agent_runs SET turn = turn + 1, run_version = pg_temp.id(803)
  WHERE organization = 'red' AND id = pg_temp.id(11);
SELECT pg_temp.verify((SELECT array_agg(run_version ORDER BY run_version)
  FROM agent_retired_run_versions WHERE organization = 'red' AND run_id = pg_temp.id(10))
  = ARRAY[pg_temp.id(71), pg_temp.id(801)], 'retired versions isolated by run');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'blue';
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_retired_run_versions), 'no foreign versions');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_load_driver('red',pg_temp.id(10))),
                      'no foreign run snapshot');
COMMIT;
RESET ROLE;
\echo 'Verified independent driver selection, transition versions and rollback under a shared owner'
