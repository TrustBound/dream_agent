GRANT SELECT,INSERT ON agent_wait_history TO fixture_writer,agent_runtime;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by) VALUES ('red',pg_temp.id(42001),'lee');
INSERT INTO agent_run_trees(organization,root_run_id,generation) VALUES ('red',pg_temp.id(42000),0);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(42000),pg_temp.id(42001),pg_temp.id(42003),'worker','v1',
    pg_temp.id(42002),pg_temp.id(42000),0,agent_path,ARRAY[pg_temp.id(42003)],'ready',
    started_by,started_by_roles,limits,mode,'automatic' FROM agent_runs
    WHERE organization='red' AND id=pg_temp.id(8100);
SELECT pg_temp.reject($q$SELECT agent_observe_run('red',pg_temp.id(42000),pg_temp.id(42002),NULL)$q$,'23502');
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
UPDATE agent_runs SET status='waiting',run_version=pg_temp.id(42004) WHERE id=pg_temp.id(42000);
SELECT pg_temp.verify(agent_observe_run('red',pg_temp.id(42000),pg_temp.id(42002),
  'on_pause_or_finish') IS NULL,'same writer cannot return its uncommitted pause');
ROLLBACK;
