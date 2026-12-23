-- A different database connection has no session state from the writer.
SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT driver = 'manual' AND status = 'running'
  AND run_version = pg_temp.id(802) AND definition_version = 'v1'
  FROM agent_load_driver('red',pg_temp.id(10))), 'manual driver and version after reconnect');
SELECT pg_temp.verify((SELECT driver = 'automatic' AND status = 'running'
  AND run_version = pg_temp.id(803) AND definition_version = 'v1'
  FROM agent_load_driver('red',pg_temp.id(11))), 'automatic driver and version after reconnect');
SELECT pg_temp.verify((SELECT generation = 2 AND owner = pg_temp.id(401)
  FROM agent_run_trees WHERE organization = 'red' AND root_run_id = pg_temp.id(10)),
  'same owner through both transitions');
COMMIT;
RESET ROLE;
\echo 'Verified driver snapshots on a new database connection'
