BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(w.trigger_id=pg_temp.id(89502)
  AND w.target_id=pg_temp.id(89500) AND w.disposition='consumed' AND w.claimed_generation=1
  AND r.capacity_ref=pg_temp.id(89512) AND r.worker=pg_temp.id(89510))
  FROM agent_wakeups w LEFT JOIN agent_work_receipts r USING(organization,trigger_id,target_id)
  WHERE w.root_run_id IN (pg_temp.id(89500),pg_temp.id(89600))), 'one disposition and receipt for the accepted start');
SELECT pg_temp.verify(EXISTS(SELECT FROM agent_run_trees t JOIN agent_runs r USING(organization,root_run_id)
  WHERE t.root_run_id=pg_temp.id(89600) AND t.owner IS NULL AND t.generation=0
    AND r.status='waiting' AND r.run_version=pg_temp.id(89602)), 'unrelated parked tree stayed dormant');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM (:discovery) w
  WHERE w.root_run_id IN (pg_temp.id(89500),pg_temp.id(89600))), 'neither target dispatches again');
ROLLBACK;
