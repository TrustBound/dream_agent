BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_work_receipts),'hide another tenant’s work receipts');
COMMIT;

BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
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
