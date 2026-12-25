BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify((SELECT owner=pg_temp.id(39081) AND generation=2 FROM agent_run_trees WHERE root_run_id=pg_temp.id(39000))
  AND (SELECT count(*)=2 AND bool_and(ending='parked') FROM agent_process_exits
    WHERE run_id IN (pg_temp.id(39000),pg_temp.id(39010)))
  AND (SELECT claimed_generation=2 FROM agent_wakeups WHERE trigger_id=pg_temp.id(39090))
  AND (SELECT generation=1 AND owner_id=pg_temp.id(39080) FROM agent_tree_releases WHERE root_run_id=pg_temp.id(39000)),
  'one durable wake after release with distinct process histories');
COMMIT;
\echo Verified active and warm children retain ownership and one committed wake reclaims a parked tree
