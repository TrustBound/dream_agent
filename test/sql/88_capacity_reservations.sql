SET ROLE fixture_migrator;
GRANT SELECT, INSERT, UPDATE ON agent_capacity_reservations TO agent_runtime;
GRANT SELECT ON agent_capacity_reservations TO fixture_writer;
RESET ROLE;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by) VALUES('red',pg_temp.id(89001),'lee');
INSERT INTO agent_run_trees(organization,root_run_id,generation) VALUES('red',pg_temp.id(89000),0);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(89000),pg_temp.id(89001),pg_temp.id(89003),'worker','v1',
    pg_temp.id(89002),pg_temp.id(89000),0,agent_path,ARRAY[pg_temp.id(89003)],'ready',
    started_by,started_by_roles,limits,mode,'manual' FROM agent_runs
    WHERE organization='red' AND id=pg_temp.id(8100);
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
CREATE FUNCTION pg_temp.reserve(n integer) RETURNS boolean LANGUAGE sql AS $$
  SELECT agent_reserve_slot('red',pg_temp.id(89010),pg_temp.id(89011),pg_temp.id(n),pg_temp.id(89002),pg_temp.id(89000))
$$;
CREATE FUNCTION pg_temp.slot_request(tx xid8, observed bigint, reservation integer, allowed boolean)
RETURNS agent_work_admission LANGUAGE sql AS $$
  SELECT ROW(tx,'red',pg_temp.id(89010),pg_temp.id(89000),pg_temp.id(89002),pg_temp.id(89000),
    pg_temp.id(89002),observed,pg_temp.id(reservation),allowed)::agent_work_admission
$$;
SELECT pg_temp.verify(pg_temp.reserve(89012),'initial slot');
SELECT pg_temp.verify(NOT pg_temp.reserve(89013),'busy slot');
SELECT pg_temp.verify(agent_claim_reserved_work(pg_temp.slot_request(pg_current_xact_id(),0,89012,false),
  9007199254740993) IS NULL,'ineligible claim leaves work ready');
SELECT pg_temp.reject($q$SELECT agent_claim_reserved_work(pg_temp.slot_request(pg_current_xact_id(),0,89013,true),
  9007199254740993)$q$,'55000');
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_current_xact_id() AS reserved_tx \gset
SELECT pg_temp.verify((agent_claim_reserved_work(pg_temp.slot_request(pg_current_xact_id(),0,89012,true),
  9007199254740993)).claimed_generation=1,'reserve through commit');
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
CREATE TEMP TABLE reservation_evidence AS SELECT pg_temp.slot_request(:'reserved_tx'::xid8,0,89012,true) AS original;
SELECT pg_temp.verify((agent_lock_reserved_work(original,pg_temp.slot_request(pg_current_xact_id(),1,89012,true))).driver='manual',
  'manual work remains manual after recovering the reservation') FROM reservation_evidence;
SELECT pg_temp.verify(NOT agent_release_slot('blue',pg_temp.id(89010),pg_temp.id(89012)), 'foreign release refused');
SELECT pg_temp.verify(agent_release_slot('red',pg_temp.id(89010),pg_temp.id(89012)), 'release exact slot');
SELECT pg_temp.verify(pg_temp.reserve(89013),'slot reusable');
SELECT pg_temp.verify(NOT agent_release_slot('red',pg_temp.id(89010),pg_temp.id(89012)), 'old release harmless');
SELECT pg_temp.reject($q$SELECT agent_lock_reserved_work(original,pg_temp.slot_request(pg_current_xact_id(),1,89012,true))
  FROM reservation_evidence$q$,'55000');
SELECT pg_temp.reject('UPDATE agent_capacity_reservations SET claimed_in=NULL WHERE capacity_ref=pg_temp.id(89012)','23514');
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_capacity_reservations),'pool is private to the managed runtime');
ROLLBACK;
