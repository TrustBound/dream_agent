GRANT SELECT, INSERT, UPDATE, DELETE ON agent_helper_steps TO fixture_writer;
SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization='red';

-- The scenario uses the existing test tree's ownership and the configured
-- two-agent example. One tree inherits unfinished counting, one opts out.
INSERT INTO agent_sessions(organization,id,created_by,input_order)
SELECT 'red',pg_temp.id(n+1),'lee','shared' FROM unnest(ARRAY[8100,8200]) n;
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
SELECT t.organization,pg_temp.id(n),t.owner,t.generation,t.lease_until
FROM agent_run_trees t CROSS JOIN unnest(ARRAY[8100,8200]) n
WHERE t.organization='red' AND t.root_run_id=pg_temp.id(10);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
SELECT 'red',pg_temp.id(n),pg_temp.id(n+1),pg_temp.id(70),'lead','v1',
  pg_temp.id(n+2),pg_temp.id(n),0,'lead',ARRAY[pg_temp.id(70)],'running','lee',ARRAY['member'],
  CASE n WHEN 8100 THEN '{"depth":3,"concurrent_agents":2,"budget":"tree-a"}'::jsonb
    ELSE '{"depth":3,"concurrent_agents":2,"agent_counting":"count_executing","budget":"tree-b"}'::jsonb END,
  'standard','automatic'
FROM unnest(ARRAY[8100,8200]) n;

CREATE FUNCTION pg_temp.spawn(parent integer,child integer,worker integer,claim bigint)
RETURNS agent_steps LANGUAGE sql AS $$
 SELECT agent_start_helper('red',pg_temp.id(parent),pg_temp.id(worker),claim,pg_temp.id(parent+2),
   ROW(pg_temp.id(child),pg_temp.id(child+1),pg_temp.id(child+2),pg_temp.id(72),'research','v2',
       'per_source',pg_temp.id(child+3))::agent_helper_start)
$$;
SELECT pg_temp.reject('SELECT pg_temp.spawn(8100,8110,401,1)','55000');
SELECT pg_temp.reject($q$SELECT agent_check_tree_capacity('red',pg_temp.id(8100),4,NULL)$q$,'23514');
SELECT pg_temp.reject($q$SELECT agent_start_helper('red',pg_temp.id(8100),pg_temp.id(401),2,
  pg_temp.id(8101),ROW(pg_temp.id(8110),pg_temp.id(8111),pg_temp.id(8112),pg_temp.id(72),
  'research','v2','shared',pg_temp.id(8113))::agent_helper_start)$q$,'55000');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_sessions WHERE id=pg_temp.id(8111)),
  'stale owner left no orphan session');
SELECT pg_temp.verify((SELECT kind='agent_spawned' AND run_id=pg_temp.id(8100)
  AND session_id=pg_temp.id(8101) AND sequence=1 FROM pg_temp.spawn(8100,8110,401,2)),
  'parent has its own spawn record');
SELECT FROM pg_temp.spawn(8200,8210,401,2);
SELECT pg_temp.verify((SELECT r.parent_run_id=pg_temp.id(8100) AND r.root_run_id=pg_temp.id(8100)
    AND r.agent_ref=pg_temp.id(72) AND r.definition_version='v2'
    AND r.agent_refs=ARRAY[pg_temp.id(70),pg_temp.id(72)] AND r.depth=1
    AND r.limits->>'budget'='tree-a' AND r.started_by='lee' AND r.mode='standard'
    AND r.session_id=pg_temp.id(8111) AND s.input_order='per_source'
    AND j.sequence=1 AND j.kind='user_message' AND j.payload_ref=pg_temp.id(8113)
    FROM agent_runs r JOIN agent_sessions s ON r.session_id=s.id
    JOIN agent_steps j ON (j.organization,j.run_id)=(r.organization,r.id)
    WHERE r.organization='red' AND r.id=pg_temp.id(8110)), 'isolated journal, caller, budget and ancestry');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT agent_finish_step('red',pg_temp.id(n),pg_temp.id(401),2,1,NULL,
    '{}','{}','{}','{}') FROM unnest(ARRAY[8100,8110,8200,8210]) n;
UPDATE agent_runs SET status='waiting',run_version=pg_temp.id(8114) WHERE organization='red' AND id=pg_temp.id(8110);
UPDATE agent_runs SET status='waiting',run_version=pg_temp.id(8214) WHERE organization='red' AND id=pg_temp.id(8210);
SELECT pg_temp.reject('SELECT pg_temp.spawn(8100,8120,401,2)','23514');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_runs WHERE id=pg_temp.id(8120)),
  'default counts the waiting helper');
SELECT FROM pg_temp.spawn(8200,8220,401,2);
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT FROM agent_finish_step('red',pg_temp.id(8200),pg_temp.id(401),2,2,NULL,'{}','{}','{}','{}');
SELECT FROM agent_finish_step('red',pg_temp.id(8220),pg_temp.id(401),2,1,NULL,'{}','{}','{}','{}');
SELECT pg_temp.reject('SELECT pg_temp.spawn(8210,8240,401,2)','55000');
SELECT pg_temp.reject($q$SELECT agent_resume_member('red',pg_temp.id(8210),pg_temp.id(401),2,
  pg_temp.id(8214),pg_temp.id(8215))$q$,'23514');
SELECT pg_temp.verify((SELECT status='waiting' AND run_version=pg_temp.id(8214) FROM agent_runs
  WHERE organization='red' AND id=pg_temp.id(8210)), 'resume needs a free slot when counting executing agents');
UPDATE agent_runs SET status='waiting',run_version=pg_temp.id(8224) WHERE organization='red' AND id=pg_temp.id(8220);
SELECT pg_temp.verify((SELECT status='running' FROM agent_resume_member('red',pg_temp.id(8210),
  pg_temp.id(401),2,pg_temp.id(8214),pg_temp.id(8215))),'resume after a slot opens');
SELECT FROM agent_resume_member('red',pg_temp.id(8110),pg_temp.id(401),2,
  pg_temp.id(8114),pg_temp.id(8115));
SELECT FROM agent_start_step('red',pg_temp.id(8110),pg_temp.id(401),2,'run_finished',NULL,NULL,NULL,'{}');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT FROM agent_finish_step('red',pg_temp.id(8110),pg_temp.id(401),2,2,pg_temp.id(8116),
  '{}','{}','{}','{}');
UPDATE agent_runs SET status='finished',run_version=pg_temp.id(8117),finished_at=now()
  WHERE organization='red' AND id=pg_temp.id(8110);
UPDATE agent_run_trees SET generation=generation+1 WHERE organization='red' AND root_run_id=pg_temp.id(8100);
SELECT pg_temp.reject('SELECT pg_temp.spawn(8100,8120,401,2)','55000');
SELECT pg_temp.reject($q$SELECT agent_start_helper_report('red',pg_temp.id(8100),pg_temp.id(401),2,
  pg_temp.id(8110),pg_temp.id(8117),2)$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_start_helper_report('red',pg_temp.id(8200),pg_temp.id(401),2,
  pg_temp.id(8110),pg_temp.id(8117),2)$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_start_helper_report('red',pg_temp.id(8100),pg_temp.id(401),3,
  pg_temp.id(8110),pg_temp.id(8115),2)$q$,'55000');
SELECT pg_temp.verify((SELECT kind='agent_report' AND run_id=pg_temp.id(8100)
    AND payload_ref=pg_temp.id(8116) AND sequence=2 AND session_id=pg_temp.id(8101)
    FROM agent_start_helper_report('red',pg_temp.id(8100),pg_temp.id(401),3,
      pg_temp.id(8110),pg_temp.id(8117),2)), 'only the current owner links the final report');
SELECT pg_temp.reject($q$SELECT agent_start_helper_report('red',pg_temp.id(8100),pg_temp.id(401),3,
  pg_temp.id(8110),pg_temp.id(8117),2)$q$,'23505');
SELECT pg_temp.verify((SELECT count(*)=2 FROM agent_steps WHERE organization='red'
  AND run_id=pg_temp.id(8100)), 'a duplicate report cannot create another parent step');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify((SELECT state='finished' AND kind='agent_report' AND payload_ref=pg_temp.id(8116)
  FROM agent_finish_step('red',pg_temp.id(8100),pg_temp.id(401),3,2,NULL,'{}','{}','{}','{}')),
  'finish the parent report after the link commits');
SELECT FROM pg_temp.spawn(8100,8120,401,3);
SET LOCAL dream_agent.organization='blue';
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_helper_steps),'helper links obey tenant scope');
COMMIT;
