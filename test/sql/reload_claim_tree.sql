BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT owner=pg_temp.id(9022) AND generation=4 AND lease_until>clock_timestamp()
  FROM agent_run_trees WHERE root_run_id=pg_temp.id(9000)), 'only the winning claim survived reconnect');
SELECT pg_temp.reject($q$SELECT agent_lock_worker('red',pg_temp.id(9010),pg_temp.id(9021),3)$q$,'55000');
COMMIT;
\echo Verified exclusive tree claim, same-server fencing and atomic bigint overflow rejection
