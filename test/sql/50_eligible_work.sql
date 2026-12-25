BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by) VALUES('red',pg_temp.id(40001),'lee');
INSERT INTO agent_run_trees(organization,root_run_id,generation) VALUES('red',pg_temp.id(40000),0);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(40000),pg_temp.id(40001),pg_temp.id(40003),'worker','v1',
    pg_temp.id(40002),pg_temp.id(40000),0,agent_path,ARRAY[pg_temp.id(40003)],'ready',
    started_by,started_by_roles,limits,mode,'manual' FROM agent_runs
    WHERE organization='red' AND id=pg_temp.id(8100);
SELECT agent_enqueue_wakeup('red',ROW(pg_temp.id(n),pg_temp.id(40000),'resume'),pg_temp.id(40000),now())
  FROM unnest(ARRAY[40010,40011]) n;
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
CREATE FUNCTION pg_temp.take_work(worker integer, trigger_key integer, generation bigint, reservation uuid,
  eligible boolean, checked xid8) RETURNS agent_wakeups LANGUAGE sql AS $$
  SELECT agent_claim_eligible_work(ROW(checked,'red',pg_temp.id(worker),pg_temp.id(40000),pg_temp.id(trigger_key),
    pg_temp.id(40000),pg_temp.id(40002),generation,reservation,eligible)::agent_work_admission,9007199254740993)
$$;
SELECT pg_temp.verify(pg_temp.take_work(40030,40010,0,NULL,true,pg_current_xact_id()) IS NULL,
  'capacity unavailable');
SELECT pg_temp.verify(pg_temp.take_work(40030,40010,0,pg_temp.id(40040),false,pg_current_xact_id()) IS NULL,
  'ineligible work remains queued');
SELECT pg_temp.verify(pg_temp.take_work(40030,40010,0,pg_temp.id(40040),true,NULL) IS NULL,
  'missing transaction evidence cannot admit work');
SELECT pg_temp.verify((SELECT count(*)=2 AND bool_and(disposition='ready') FROM agent_wakeups
  WHERE root_run_id=pg_temp.id(40000)) AND (SELECT owner IS NULL FROM agent_run_trees WHERE root_run_id=pg_temp.id(40000)),
  'no trigger or ownership changes during capacity loss');
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify((pg_temp.take_work(40030,40010,0,pg_temp.id(40040),true,pg_current_xact_id())).claimed_generation=1,
  'capacity recovery admits work');
SELECT pg_temp.verify(pg_temp.take_work(40030,40010,1,pg_temp.id(40040),true,pg_current_xact_id()) IS NULL,
  'same generation cannot replay a claim');
SELECT pg_temp.verify(pg_temp.take_work(40031,40011,1,pg_temp.id(40041),true,pg_current_xact_id()) IS NULL,
  'a different live owner cannot take another trigger');
SELECT pg_temp.verify((pg_temp.take_work(40030,40011,1,pg_temp.id(40042),true,pg_current_xact_id())).claimed_generation=1,
  'the active owner can admit another trigger without increasing generation');
ROLLBACK;
