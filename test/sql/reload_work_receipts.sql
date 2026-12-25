BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('blue');
CREATE FUNCTION pg_temp.original_claim(transaction_id xid8) RETURNS agent_work_admission
LANGUAGE sql AS $$
  SELECT ROW(transaction_id,'red',pg_temp.id(40030),pg_temp.id(40000),pg_temp.id(40010),
    pg_temp.id(40000),pg_temp.id(40002),0,pg_temp.id(40040),true)::agent_work_admission
$$;
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_load_work_receipt(
  pg_temp.original_claim(:'original_transaction'::xid8))), 'hide exact receipt across organizations');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_work_receipts),'hide another tenant’s work receipts');
COMMIT;

BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(claimed_generation=1)
  FROM agent_load_work_receipt(pg_temp.original_claim(:'original_transaction'::xid8))),
  'recover only the original generation after takeover');
WITH changed(patch) AS (VALUES
  (jsonb_build_object('organization','blue')), (jsonb_build_object('worker',pg_temp.id(40031))),
  (jsonb_build_object('capacity_ref',pg_temp.id(40041))), (jsonb_build_object('checked_in',pg_current_xact_id())),
  (jsonb_build_object('trigger_id',pg_temp.id(40011))), (jsonb_build_object('target_id',pg_temp.id(40001))),
  (jsonb_build_object('tree_id',pg_temp.id(40001))), (jsonb_build_object('run_version',pg_temp.id(40003))),
  (jsonb_build_object('observed_generation',1)), (jsonb_build_object('eligible',false))
)
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM changed CROSS JOIN LATERAL agent_load_work_receipt(
  jsonb_populate_record(pg_temp.original_claim(:'original_transaction'::xid8),patch))),
  'reject every mismatched admission field independently');
SELECT pg_temp.verify((SELECT count(*)=2 FROM agent_work_receipts
  WHERE trigger_id=pg_temp.id(40010) AND target_id=pg_temp.id(40000))
  AND NOT EXISTS(SELECT FROM agent_work_receipts WHERE trigger_id=pg_temp.id(40011)),
  'no committed receipt for a skipped claim or a pending target');
SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_work_receipts
  WHERE organization='red' AND worker=pg_temp.id(40030) AND capacity_ref=pg_temp.id(40040)
    AND trigger_id=pg_temp.id(40010) AND target_id=pg_temp.id(40000) AND root_run_id=pg_temp.id(40000)
    AND run_version=pg_temp.id(40002) AND observed_generation=0 AND claimed_generation=1
    AND checked_in=:'original_transaction'::xid8),'recover the original reservation after takeover');
SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_work_receipts
  WHERE worker=pg_temp.id(40031) AND capacity_ref=pg_temp.id(40041)
    AND observed_generation=1 AND claimed_generation=2 AND checked_in<>:'original_transaction'::xid8),
  'capacity reused after a miss has only the later committed receipt');
SELECT pg_temp.reject('UPDATE agent_work_receipts SET capacity_ref=pg_temp.id(40042)','23514');
SELECT pg_temp.reject('DELETE FROM agent_work_receipts','23514');
SELECT pg_temp.reject('TRUNCATE agent_work_receipts','23514');
COMMIT;
\echo Verified reservation receipts after contention, rollback and takeover
