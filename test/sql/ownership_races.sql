BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by,input_order)
 SELECT 'red',pg_temp.id(n+1),'lee','shared' FROM unnest(ARRAY[65000,65100,65200,65300,65400]) n;
INSERT INTO agent_run_trees(organization,root_run_id,generation)
 SELECT 'red',pg_temp.id(n),0 FROM unnest(ARRAY[65000,65100,65200,65300,65400]) n;
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
 SELECT 'red',pg_temp.id(n),pg_temp.id(n+1),pg_temp.id(n+3),'worker','v1',pg_temp.id(n+2),pg_temp.id(n),
    0,agent_path,ARRAY[pg_temp.id(n+3)],'running','lee','{}',limits,mode,'manual'
 FROM agent_runs CROSS JOIN unnest(ARRAY[65000,65100,65200,65300,65400]) n
 WHERE organization='red' AND id=pg_temp.id(8100);
INSERT INTO agent_action_revisions VALUES('red',pg_temp.id(65105),pg_temp.id(65106),pg_temp.id(65107));
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify((agent_claim_tree('red',pg_temp.id(n),pg_temp.id(n+4),9007199254740993)).generation=1,
 'initial owner') FROM unnest(ARRAY[65000,65100,65200,65300,65400]) n;
SELECT FROM agent_begin_drain(pg_temp.id(65404),pg_temp.id(65405));
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT FROM agent_start_step('red',pg_temp.id(65300),pg_temp.id(65304),1,'run_finished',NULL,NULL,NULL,'{}');
COMMIT;
