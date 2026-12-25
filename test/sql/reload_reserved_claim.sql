-- Migration 88 committed a manual claim and lost its reply. Reconcile
-- after the storage restart. No signal is needed for an expired tree.
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM (:discovery) w WHERE w.trigger_id=pg_temp.id(89002)),
  'the manual claim remains with its current owner');
UPDATE agent_run_trees SET lease_until='-infinity' WHERE organization='red' AND root_run_id=pg_temp.id(89000);
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(disposition='claimed' AND claimed_generation=1)
  FROM (:discovery) w WHERE w.organization='red' AND w.trigger_id=pg_temp.id(89002)
    AND w.target_id=pg_temp.id(89000)), 'expired claim rediscovered without a new hint');
SELECT pg_temp.verify(NOT agent_reserve_slot('red',pg_temp.id(89300),pg_temp.id(89011),pg_temp.id(89301),
  pg_temp.id(89002),pg_temp.id(89000)), 'expiry cannot silently reuse an active slot');
-- This fixture has no started worker. The allocator has confirmed release.
SELECT pg_temp.verify(agent_release_slot('red',pg_temp.id(89010),pg_temp.id(89012)), 'release original reservation');
SELECT pg_temp.verify(agent_reserve_slot('red',pg_temp.id(89300),pg_temp.id(89011),pg_temp.id(89301),
  pg_temp.id(89002),pg_temp.id(89000)), 'return capacity under a fresh reservation');
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify((agent_claim_reserved_work(ROW(pg_current_xact_id(),'red',pg_temp.id(89300),
  pg_temp.id(89000),pg_temp.id(89002),pg_temp.id(89000),pg_temp.id(89002),1,
  pg_temp.id(89301),true)::agent_work_admission,9007199254740993)).claimed_generation=2,
  'reclaim the same target under a fresh generation');
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM (:discovery) w WHERE w.trigger_id=pg_temp.id(89002))
  AND (SELECT array_agg(claimed_generation ORDER BY claimed_generation)=ARRAY[1,2]::bigint[]
       FROM agent_work_receipts WHERE trigger_id=pg_temp.id(89002))
  AND EXISTS(SELECT FROM agent_runs WHERE id=pg_temp.id(89000) AND status='ready'
    AND driver='manual' AND run_version=pg_temp.id(89002)), 'retain both claims without manual advancement');
ROLLBACK;
\echo Verified restart and reclaimed manual work on capacity return after lease expiry
