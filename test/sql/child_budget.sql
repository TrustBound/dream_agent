-- A parked lead and its child share the existing tree lease. Pin the same
-- tree terms on both attempts and a converted organization cap on the child.
SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
INSERT INTO agent_sessions (organization,id,created_by,input_order)
  VALUES ('red',pg_temp.id(7400),'lee','shared');
INSERT INTO agent_run_trees (organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(7401),owner,generation,lease_until
  FROM agent_run_trees WHERE organization='red' AND root_run_id=pg_temp.id(10);
INSERT INTO agent_runs (organization,id,session_id,agent_ref,agent_name,definition_version,
  run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
  limits,mode,driver)
VALUES ('red',pg_temp.id(7401),pg_temp.id(7400),pg_temp.id(70),'lead','v1',
  pg_temp.id(7402),pg_temp.id(7401),0,'lead',ARRAY[pg_temp.id(70)],'running',
  'lee','{}','{}','explicit','manual');
INSERT INTO agent_budgets (organization,id,scope,amount,unit,spend_mode)
  VALUES ('red',pg_temp.id(7410),'tree',5000000,'microdollars','reservation'),
         ('red',pg_temp.id(7411),'organization',500,'credits','reported_spend');
SELECT FROM agent_start_step('red',pg_temp.id(7401),pg_temp.id(401),2,'model_call',
  NULL,NULL,NULL,ARRAY[ROW(pg_temp.id(7420),'example','small')::agent_billable_dispatch]);
INSERT INTO agent_exposure
  (organization,budget_id,attempt_id,bound_amount,outstanding_amount,price_version)
VALUES ('red',pg_temp.id(7410),pg_temp.id(7420),1250,1250,'catalog');
UPDATE agent_runs SET status='waiting',run_version=pg_temp.id(7405) WHERE organization='red' AND id=pg_temp.id(7401);

INSERT INTO agent_runs (organization,id,session_id,agent_ref,agent_name,definition_version,
  run_version,root_run_id,parent_run_id,depth,agent_path,agent_refs,status,started_by,
  started_by_roles,limits,mode,driver)
SELECT organization,pg_temp.id(7403),session_id,pg_temp.id(72),'child','v1',
  pg_temp.id(7404),root_run_id,id,depth+1,'lead/child',array_append(agent_refs,pg_temp.id(72)),
  'running',started_by,started_by_roles,limits,mode,driver
FROM agent_lock_worker('red',pg_temp.id(7401),pg_temp.id(401),2);
SELECT FROM agent_start_step('red',pg_temp.id(7403),pg_temp.id(401),2,'model_call',
  NULL,NULL,NULL,ARRAY[ROW(pg_temp.id(7421),'example','small')::agent_billable_dispatch]);
-- A child cannot override the inherited mode on the same budget.
SELECT pg_temp.reject($q$INSERT INTO agent_exposure
  (organization,budget_id,attempt_id,price_version,spend_mode)
  VALUES ('red',pg_temp.id(7410),pg_temp.id(7421),'catalog','reported_spend')$q$, '23514');
INSERT INTO agent_exposure
  (organization,budget_id,attempt_id,bound_amount,outstanding_amount,price_version)
SELECT organization,budget_id,pg_temp.id(7421),bound_amount,bound_amount,price_version
FROM agent_exposure WHERE organization='red' AND attempt_id=pg_temp.id(7420);
INSERT INTO agent_exposure
  (organization,budget_id,attempt_id,price_version,conversion_version)
VALUES ('red',pg_temp.id(7411),pg_temp.id(7421),'catalog','credits-v1');
COMMIT;
RESET ROLE;
