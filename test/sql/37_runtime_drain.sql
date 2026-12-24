SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version)=ARRAY[37],
  'runtime drain schema version');
SELECT pg_temp.verify(row_security_active('agent_runtime_admissions') AND row_security_active('agent_tree_releases'),
  'owner cannot bypass runtime admission or tenant release isolation');
GRANT SELECT,INSERT,UPDATE ON agent_runtime_admissions,agent_tree_releases,agent_run_trees,
  agent_runs,agent_process_starts,agent_process_exits,agent_wakeups TO agent_runtime;
GRANT SELECT ON agent_tree_releases TO fixture_writer;
RESET ROLE;
SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT FROM agent_begin_drain(pg_temp.id(27080),pg_temp.id(27081))$q$,'42501');
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  SELECT 'red',pg_temp.id(n+1),'lee','shared' FROM unnest(ARRAY[27000,27010,27020,27030]) n;
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(27000),pg_temp.id(27080),2,lease_until FROM agent_run_trees
    WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,parent_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
  SELECT organization,pg_temp.id(n),pg_temp.id(n+1),pg_temp.id(n+3),'worker','v1',
    pg_temp.id(n+2),pg_temp.id(27000),CASE WHEN n<>27000 THEN pg_temp.id(27000) END,depth,agent_path,
    CASE WHEN n=27000 THEN ARRAY[pg_temp.id(27003)] ELSE ARRAY[pg_temp.id(27003),pg_temp.id(n+3)] END,
    CASE WHEN n=27000 THEN 'waiting' ELSE 'running' END,started_by,started_by_roles,limits,mode,
    CASE WHEN n=27030 THEN 'manual' ELSE 'automatic' END
    FROM agent_runs CROSS JOIN unnest(ARRAY[27000,27010,27020,27030]) n
    WHERE organization='red' AND id=pg_temp.id(CASE WHEN n=27000 THEN 8200 ELSE 8210 END);
SELECT FROM agent_enqueue_wakeup('red',ROW(pg_temp.id(27100),pg_temp.id(27010),'resume'),pg_temp.id(27000),now());
SELECT FROM agent_start_step('red',pg_temp.id(27010),pg_temp.id(27080),2,'model_call',NULL,NULL,pg_temp.id(27014),'{}');
COMMIT;
RESET ROLE;
SET ROLE agent_runtime;
BEGIN;
SELECT agent_use_runtime_scope();
CREATE FUNCTION pg_temp.release_tree() RETURNS agent_tree_releases LANGUAGE sql AS $$
 SELECT agent_release_tree('red',pg_temp.id(27000),pg_temp.id(27080),2,
   ARRAY[ROW(pg_temp.id(27101),pg_temp.id(27020),'transfer')::agent_work_target])
$$;
SELECT pg_temp.reject($q$SELECT FROM agent_begin_drain(pg_temp.id(27080),NULL)$q$,'42501');
SELECT agent_register_process('red',pg_temp.id(27010),pg_temp.id(27080),2,pg_temp.id(27012),pg_temp.id(27015),3);
SELECT pg_temp.verify((agent_claim_wakeup('red',pg_temp.id(27000),pg_temp.id(27080),2,
    pg_temp.id(27100),pg_temp.id(27010))).claimed_generation=2,'record the original owner of the pending trigger');
SELECT pg_temp.verify(agent_claim_wakeup('red',pg_temp.id(27000),pg_temp.id(27080),2,
    pg_temp.id(27100),pg_temp.id(27010)) IS NULL,'a second claim of the same work loses');
SELECT pg_temp.reject($q$SELECT FROM pg_temp.release_tree()$q$,'55000');
COMMIT;

BEGIN;
SELECT agent_use_runtime_scope();
SELECT FROM agent_begin_drain(pg_temp.id(27080),pg_temp.id(27081));
ROLLBACK;
BEGIN;
SELECT agent_use_runtime_scope();
SELECT agent_require_admission(pg_temp.id(27080));
SELECT FROM agent_begin_drain(pg_temp.id(27080),pg_temp.id(27081));
COMMIT;
BEGIN;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify((agent_begin_drain(pg_temp.id(27080),pg_temp.id(27082))).drain_authority=pg_temp.id(27081),
  'repeat drain preserves the original authorization record');
SELECT pg_temp.reject($q$SELECT agent_require_admission(pg_temp.id(27080))$q$,'55000');
SELECT pg_temp.reject($q$SELECT FROM agent_claim_wakeup('red',pg_temp.id(27000),pg_temp.id(27080),2,
    pg_temp.id(27100),pg_temp.id(27010))$q$,'55000');
SELECT pg_temp.reject($q$INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT 'blue',pg_temp.id(27090),owner,generation,lease_until FROM agent_run_trees WHERE root_run_id=pg_temp.id(27000)$q$,'55000');
SELECT pg_temp.reject($q$UPDATE agent_wakeups SET disposition='claimed',claimed_generation=2
    WHERE trigger_id=pg_temp.id(27100)$q$,'55000');
SELECT pg_temp.reject($q$INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,parent_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
    SELECT organization,pg_temp.id(27040),session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,parent_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver FROM agent_runs
    WHERE id=pg_temp.id(27010)$q$,'55000');
SELECT pg_temp.reject($q$UPDATE agent_run_trees SET generation=3 WHERE root_run_id=pg_temp.id(27000)$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_register_process('red',pg_temp.id(27020),pg_temp.id(27080),2,
  pg_temp.id(27022),pg_temp.id(27025),3)$q$,'55000');
SELECT pg_temp.reject($q$SELECT FROM pg_temp.release_tree()$q$,'55000');
-- Reuse migration 24's exact finite renewal fixture.
SELECT pg_temp.verify((agent_renew_tree('red',pg_temp.id(27000),pg_temp.id(27080),2,
  9007199254740993)).generation=2,
  'a parked lead keeps renewing for a child while intake is closed');
COMMIT;
RESET ROLE;

SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_finish_step('red',pg_temp.id(27010),pg_temp.id(27080),2,1,pg_temp.id(27016),'{}','{}','{}','{}');
SELECT FROM agent_record_process_exit('red',pg_temp.id(27010),pg_temp.id(27080),2,pg_temp.id(27012),pg_temp.id(27015),'drained');
COMMIT;
RESET ROLE;
SET ROLE agent_runtime;
BEGIN;
SELECT agent_use_runtime_scope();
SELECT pg_temp.reject($q$SELECT FROM agent_release_tree('red',pg_temp.id(27000),pg_temp.id(27080),2,NULL)$q$,'22023');
SELECT pg_temp.reject($q$SELECT FROM agent_release_tree('red',pg_temp.id(27000),pg_temp.id(27080),2,'{}')$q$,'55000');
SELECT pg_temp.reject($q$SELECT FROM agent_release_tree('red',pg_temp.id(27000),pg_temp.id(27080),2,
   ARRAY[ROW(pg_temp.id(27101),pg_temp.id(27030),'transfer')::agent_work_target])$q$,'55000');
SELECT FROM pg_temp.release_tree();
ROLLBACK;
BEGIN;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify((SELECT owner=pg_temp.id(27080) FROM agent_run_trees WHERE root_run_id=pg_temp.id(27000))
  AND NOT EXISTS(SELECT FROM agent_tree_releases)
  AND (SELECT disposition='claimed' FROM agent_wakeups WHERE trigger_id=pg_temp.id(27100))
  AND NOT EXISTS(SELECT FROM agent_wakeups WHERE trigger_id=pg_temp.id(27101)),
  'an interrupted release leaves the original ownership and queue intact');
SELECT FROM pg_temp.release_tree();
COMMIT;
RESET ROLE;
