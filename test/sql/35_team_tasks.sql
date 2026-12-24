SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version)=ARRAY[35],
  'team schema version');
SELECT pg_temp.verify(row_security_active('agent_team_tasks'),'team task isolation for the owner');
GRANT SELECT, INSERT, UPDATE, DELETE ON agent_teams,agent_team_members,agent_team_tasks,
  agent_team_dependencies TO fixture_writer;
RESET ROLE;
SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  SELECT 'red',pg_temp.id(n+1),'lee','shared' FROM unnest(ARRAY[25000,25010,25020,25030]) n;
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(25000),pg_temp.id(401),2,lease_until FROM agent_run_trees
    WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,parent_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
  SELECT organization,pg_temp.id(n),pg_temp.id(n+1),pg_temp.id(n+3),'review','v1',
    pg_temp.id(n+2),pg_temp.id(25000),CASE WHEN n<>25000 THEN pg_temp.id(25000) END,depth,agent_path,
    CASE WHEN n=25000 THEN ARRAY[pg_temp.id(25003)] ELSE ARRAY[pg_temp.id(25003),pg_temp.id(n+3)] END,
    'running',started_by,started_by_roles,limits,mode,driver FROM agent_runs
    CROSS JOIN unnest(ARRAY[25000,25010,25020,25030]) n
    WHERE organization='red' AND id=pg_temp.id(CASE WHEN n=25000 THEN 8200 ELSE 8210 END);
CREATE FUNCTION pg_temp.team_actor(n integer) RETURNS agent_team_actor LANGUAGE sql AS $$
 SELECT ROW('red',pg_temp.id(25100),pg_temp.id(n),pg_temp.id(401),2,pg_temp.id(n+2))::agent_team_actor
$$;
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_team_members),
  'no implicit membership for ordinary runs');
SELECT pg_temp.reject($q$SELECT FROM agent_register_team('red',pg_temp.id(25100),pg_temp.id(25000),
  pg_temp.id(401),2,pg_temp.id(25002),ARRAY[pg_temp.id(8200)])$q$,'23503');
SELECT FROM agent_register_team('red',pg_temp.id(25100),pg_temp.id(25000),
  pg_temp.id(401),2,pg_temp.id(25002),ARRAY[pg_temp.id(25010),pg_temp.id(25020)]);
SELECT pg_temp.verify((SELECT count(*)=3 FROM agent_team_members WHERE team_id=pg_temp.id(25100)),
  'the lead and two registered members have scoped identities');
SELECT pg_temp.reject($q$SELECT FROM agent_create_team_task(pg_temp.team_actor(25030),
  pg_temp.id(25110),pg_temp.id(25111),'{}')$q$,'55000');
SELECT FROM agent_create_team_task(pg_temp.team_actor(25000),pg_temp.id(25110),pg_temp.id(25111),'{}');
SELECT FROM agent_create_team_task(pg_temp.team_actor(25010),pg_temp.id(25120),pg_temp.id(25121),
  ARRAY[pg_temp.id(25110)]);
SELECT pg_temp.reject($q$SELECT FROM agent_create_team_task(pg_temp.team_actor(25000),
  pg_temp.id(25130),pg_temp.id(25131),ARRAY[pg_temp.id(25140)])$q$,'23503');
SELECT pg_temp.reject($q$SELECT FROM agent_create_team_task(pg_temp.team_actor(25000),
  pg_temp.id(25130),pg_temp.id(25131),ARRAY[pg_temp.id(25130)])$q$,'23514');
SELECT pg_temp.reject($q$SELECT FROM agent_claim_team_task(pg_temp.team_actor(25030),pg_temp.id(25110))$q$,'55000');
SELECT pg_temp.verify(agent_claim_team_task(pg_temp.team_actor(25010),pg_temp.id(25120)) IS NULL,
  'a pending dependency prevents a claim');
SELECT pg_temp.verify((SELECT blocked_by=ARRAY[pg_temp.id(25110)] AND (task).status='pending'
  FROM agent_load_team_tasks('red',pg_temp.id(25100),pg_temp.id(25020)) WHERE (task).id=pg_temp.id(25120)),
  'expose only the outstanding dependencies');
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((agent_claim_team_task(pg_temp.team_actor(25020),pg_temp.id(25110))).claimed_by=pg_temp.id(25020),
  'a provisional claim is visible to its transaction');
ROLLBACK;
RESET ROLE;
