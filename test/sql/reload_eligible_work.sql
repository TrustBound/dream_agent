BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify((SELECT disposition='ready' FROM agent_wakeups WHERE trigger_id=pg_temp.id(40011))
  AND (SELECT claimed_generation=1 AND disposition='claimed' FROM agent_wakeups WHERE trigger_id=pg_temp.id(40010)),
  'pending target remains available after contention');
UPDATE agent_run_trees SET lease_until=clock_timestamp() WHERE root_run_id=pg_temp.id(40000);
SELECT pg_temp.verify((agent_claim_eligible_work(ROW(pg_current_xact_id(),'red',pg_temp.id(40031),
  pg_temp.id(40000),pg_temp.id(40010),pg_temp.id(40000),pg_temp.id(40002),1,
  pg_temp.id(40041),true)::agent_work_admission,9007199254740993)).claimed_generation=2,
  'recover an unfinished work claim after expiry');
SELECT pg_temp.verify((SELECT driver='manual' AND status='ready' AND run_version=pg_temp.id(40002)
  FROM agent_runs WHERE id=pg_temp.id(40000)) AND NOT EXISTS(SELECT FROM agent_steps WHERE run_id=pg_temp.id(40000)),
  'claiming a manual target never advances its next step');
COMMIT;
\echo Verified capacity recovery, nonblocking claims, takeover and manual driver preservation
