SET ROLE fixture_migrator;
SELECT pg_temp.verify(row_security_active('agent_work_receipts'),'work receipts scoped on owner');
GRANT SELECT,INSERT ON agent_work_receipts TO agent_runtime;
GRANT SELECT,UPDATE,DELETE,TRUNCATE ON agent_work_receipts TO fixture_writer;
RESET ROLE;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
CREATE FUNCTION pg_temp.reserve_work(trigger_key integer, admission boolean)
RETURNS agent_wakeups LANGUAGE sql AS $$
  SELECT agent_claim_eligible_work(ROW(pg_current_xact_id(),'red',pg_temp.id(40030),
    pg_temp.id(40000),pg_temp.id(trigger_key),pg_temp.id(40000),pg_temp.id(40002),0,
    pg_temp.id(40040),admission)::agent_work_admission,9007199254740993)
$$;
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify(pg_temp.reserve_work(40010,false) IS NULL
  AND NOT EXISTS(SELECT FROM agent_work_receipts),'no receipt without authority');
SELECT pg_temp.verify((pg_temp.reserve_work(40010,true)).claimed_generation=1,'provisional claim');
SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_work_receipts WHERE checked_in=pg_current_xact_id()
  AND capacity_ref=pg_temp.id(40040) AND worker=pg_temp.id(40030)),'bind receipt to its claiming transaction');
ROLLBACK;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_work_receipts)
  AND (SELECT disposition='ready' FROM agent_wakeups WHERE trigger_id=pg_temp.id(40010))
  AND (SELECT owner IS NULL FROM agent_run_trees WHERE root_run_id=pg_temp.id(40000)),
  'rollback preserves pending work and removes provisional receipt');
COMMIT;
