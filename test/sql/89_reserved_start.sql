BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
CREATE TEMP TABLE manual_evidence AS
  SELECT ROW(claimed_in,organization,worker,target_id,trigger_id,target_id,trigger_id,0,capacity_ref,true)::agent_work_admission AS original
  FROM agent_capacity_reservations WHERE capacity_ref=pg_temp.id(89012);
SELECT pg_temp.reject($q$SELECT agent_start_reserved_run(original,
  ROW(pg_current_xact_id(),'red',pg_temp.id(89010),pg_temp.id(89000),pg_temp.id(89002),
      pg_temp.id(89000),pg_temp.id(89002),1,pg_temp.id(89012),true)::agent_work_admission,
  pg_temp.id(89014)) FROM manual_evidence$q$,'55000');
SELECT pg_temp.verify(status='ready','manual claim cannot auto-start') FROM agent_runs WHERE id=pg_temp.id(89000);
ROLLBACK;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by) VALUES('red',pg_temp.id(89101),'lee');
INSERT INTO agent_run_trees(organization,root_run_id,generation) VALUES('red',pg_temp.id(89100),0);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(89100),pg_temp.id(89101),pg_temp.id(89103),'worker','v1',
    pg_temp.id(89102),pg_temp.id(89100),0,agent_path,ARRAY[pg_temp.id(89103)],'ready',
    started_by,started_by_roles,limits,mode,'automatic' FROM agent_runs
    WHERE organization='red' AND id=pg_temp.id(8100);
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
CREATE FUNCTION pg_temp.reserve_start(n integer) RETURNS boolean LANGUAGE sql AS $$
  SELECT agent_reserve_slot('red',pg_temp.id(89110),pg_temp.id(89111),pg_temp.id(n),pg_temp.id(89102),pg_temp.id(89100))
$$;
CREATE FUNCTION pg_temp.start_request(tx xid8, observed bigint, reservation integer, allowed boolean)
RETURNS agent_work_admission LANGUAGE sql AS $$
  SELECT ROW(tx,'red',pg_temp.id(89110),pg_temp.id(89100),pg_temp.id(89102),pg_temp.id(89100),
    pg_temp.id(89102),observed,pg_temp.id(reservation),allowed)::agent_work_admission
$$;
SELECT pg_temp.verify(pg_temp.reserve_start(89112),'reserve start');
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify((agent_claim_reserved_work(pg_temp.start_request(pg_current_xact_id(),0,89112,true),
  9007199254740993)).claimed_generation=1,'claim before disconnect');
ROLLBACK;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_current_xact_id() AS start_tx \gset
SELECT pg_temp.verify((agent_claim_reserved_work(pg_temp.start_request(pg_current_xact_id(),0,89112,true),
  9007199254740993)).claimed_generation=1,'rollback leaves claim discoverable');
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
CREATE TEMP TABLE start_evidence AS SELECT pg_temp.start_request(:'start_tx'::xid8,0,89112,true) AS original;
SELECT pg_temp.reject($q$SELECT agent_start_reserved_run(original,
  pg_temp.start_request(pg_current_xact_id(),1,89112,false),pg_temp.id(89114)) FROM start_evidence$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_start_reserved_run(original,
  pg_temp.start_request(pg_current_xact_id(),2,89112,true),pg_temp.id(89114)) FROM start_evidence$q$,'55000');
SELECT pg_temp.verify((agent_start_reserved_run(original,pg_temp.start_request(pg_current_xact_id(),1,89112,true),
  pg_temp.id(89114))).status='running','start under original claim') FROM start_evidence;
ROLLBACK;
