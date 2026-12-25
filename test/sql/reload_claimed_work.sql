BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
CREATE FUNCTION pg_temp.admission(trigger_key integer, generation bigint, transaction_id xid8)
RETURNS agent_work_admission LANGUAGE sql AS $$
  SELECT ROW(transaction_id,r.organization,r.worker,r.root_run_id,r.trigger_id,r.target_id,
    r.run_version,generation,r.capacity_ref,true)::agent_work_admission
    FROM agent_work_receipts r WHERE r.organization='red' AND r.target_id=pg_temp.id(40000)
      AND r.trigger_id=pg_temp.id(trigger_key) AND r.claimed_generation=generation
$$;
CREATE FUNCTION pg_temp.original(trigger_key integer, generation bigint)
RETURNS agent_work_admission LANGUAGE sql AS $$
  SELECT ROW(r.checked_in,r.organization,r.worker,r.root_run_id,r.trigger_id,r.target_id,
    r.run_version,r.observed_generation,r.capacity_ref,true)::agent_work_admission
    FROM agent_work_receipts r WHERE r.organization='red' AND r.target_id=pg_temp.id(40000)
      AND r.trigger_id=pg_temp.id(trigger_key) AND r.claimed_generation=generation
$$;
SELECT pg_temp.verify((agent_lock_claimed_work(pg_temp.original(40011,2),
  pg_temp.admission(40011,2,pg_current_xact_id()))).driver='manual',
  'fresh capacity and authority recover manual readiness without advancing');
SELECT pg_temp.reject($q$SELECT agent_lock_claimed_work(pg_temp.original(40010,1),
  pg_temp.admission(40010,1,pg_current_xact_id()))$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_lock_claimed_work(pg_temp.original(40011,2),pg_temp.original(40011,2))$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_lock_claimed_work(pg_temp.original(40011,2),
  pg_temp.admission(40010,2,pg_current_xact_id()))$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_lock_claimed_work(pg_temp.original(40011,2),
  jsonb_populate_record(pg_temp.admission(40011,2,pg_current_xact_id()),'{"eligible":false}'))$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_lock_claimed_work(pg_temp.original(40011,2),
  jsonb_populate_record(pg_temp.admission(40011,2,pg_current_xact_id()),'{"capacity_ref":null}'))$q$,'55000');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_steps WHERE run_id=pg_temp.id(40000)),
  'no manual work started on admission');
SET LOCAL ROLE fixture_writer;
SET LOCAL dream_agent.organization='red';
SAVEPOINT before_change;
UPDATE agent_runs SET run_version=pg_temp.id(40096) WHERE id=pg_temp.id(40000);
SELECT pg_temp.reject($q$SELECT agent_lock_claimed_work(pg_temp.original(40011,2),
  pg_temp.admission(40011,2,pg_current_xact_id()))$q$,'55000');
ROLLBACK TO SAVEPOINT before_change;
UPDATE agent_wakeups SET disposition='ready',claimed_generation=NULL
  WHERE trigger_id=pg_temp.id(40011) AND target_id=pg_temp.id(40000);
SELECT pg_temp.reject($q$SELECT agent_lock_claimed_work(pg_temp.original(40011,2),
  pg_temp.admission(40011,2,pg_current_xact_id()))$q$,'55000');
ROLLBACK TO SAVEPOINT before_change;
UPDATE agent_run_trees SET lease_until=clock_timestamp() WHERE root_run_id=pg_temp.id(40000);
SELECT pg_temp.reject($q$SELECT agent_lock_claimed_work(pg_temp.original(40011,2),
  pg_temp.admission(40011,2,pg_current_xact_id()))$q$,'55000');
ROLLBACK;
\echo Verified historical receipts require fresh admission and live generation before dispatch
