BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_load_work_receipt(NULL)),
  'no historical claim without an admission');
SELECT pg_temp.verify((agent_claim_eligible_work(ROW(pg_current_xact_id(),'red',pg_temp.id(40030),
  pg_temp.id(40000),pg_temp.id(40010),pg_temp.id(40000),pg_temp.id(40002),0,
  pg_temp.id(40040),true)::agent_work_admission,9007199254740993)).claimed_generation=1,
  'provisional claim visible to writer');
SELECT pg_current_xact_id() AS provisional \gset
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_load_work_receipt(
  ROW(:'provisional'::xid8,'red',pg_temp.id(40030),pg_temp.id(40000),pg_temp.id(40010),
    pg_temp.id(40000),pg_temp.id(40002),0,pg_temp.id(40040),true)::agent_work_admission)),
  'the current transaction cannot prove its own commit');
ROLLBACK;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_load_work_receipt(
  ROW(:'provisional'::xid8,'red',pg_temp.id(40030),pg_temp.id(40000),pg_temp.id(40010),
    pg_temp.id(40000),pg_temp.id(40002),0,pg_temp.id(40040),true)::agent_work_admission)),
  'rollback created no historical receipt');
COMMIT;
