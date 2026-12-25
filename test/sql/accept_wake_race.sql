BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by)
  SELECT 'red',pg_temp.id(n+1),'lee' FROM unnest(ARRAY[89500,89600]) n;
INSERT INTO agent_run_trees(organization,root_run_id,generation)
  SELECT 'red',pg_temp.id(n),0 FROM unnest(ARRAY[89500,89600]) n;
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(n),pg_temp.id(n+1),pg_temp.id(n+3),'worker','v1',
    pg_temp.id(n+2),pg_temp.id(n),0,agent_path,ARRAY[pg_temp.id(n+3)],
    CASE WHEN n=89500 THEN 'ready' ELSE 'waiting' END,started_by,started_by_roles,limits,mode,'automatic'
    FROM agent_runs CROSS JOIN unnest(ARRAY[89500,89600]) n WHERE organization='red' AND id=pg_temp.id(8100);
COMMIT;
