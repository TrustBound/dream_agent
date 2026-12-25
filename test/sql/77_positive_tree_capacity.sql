SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization='red';

-- A direct adapter cannot persist a value rejected by the typed constructor.
SELECT pg_temp.reject(format(
  'UPDATE agent_runs SET limits=jsonb_set(limits,''{concurrent_agents}'',%L::jsonb)
     WHERE organization=''red'' AND id=pg_temp.id(8100)', bad
), '23514')
FROM unnest(ARRAY['0','-1','0.5','"1"','null']) bad;

UPDATE agent_runs SET limits=jsonb_set(limits,'{concurrent_agents}','1')
WHERE organization='red' AND id=pg_temp.id(8100);
SELECT pg_temp.verify((SELECT limits->>'concurrent_agents'='1' FROM agent_runs
  WHERE organization='red' AND id=pg_temp.id(8100)), 'positive capacity survives storage');
SELECT pg_temp.reject($q$
  INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
  SELECT organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    jsonb_set(limits,'{concurrent_agents}','0'),mode,driver
  FROM agent_runs WHERE organization='red' AND id=pg_temp.id(8100)
$q$, '23514');
ROLLBACK;
RESET ROLE;
