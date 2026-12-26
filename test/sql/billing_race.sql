-- The owner and the budget are independent lock domains. Give two helpers
-- one owner and the other root a separate lease.
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by)
 SELECT 'red',pg_temp.id(n+10),'lee' FROM (VALUES(98100),(98200)) v(n);
INSERT INTO agent_run_trees(organization,root_run_id,generation)
 SELECT 'red',pg_temp.id(n),0 FROM (VALUES(98100),(98200)) v(n);
SELECT FROM agent_claim_tree('red',pg_temp.id(98100),pg_temp.id(401),9007199254740993);
SELECT FROM agent_claim_tree('red',pg_temp.id(98200),pg_temp.id(403),9007199254740993);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
  run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
  limits,mode,driver)
 SELECT 'red',pg_temp.id(n),pg_temp.id(n+10),pg_temp.id(70),'lead','v1',
   pg_temp.id(n+20),pg_temp.id(n),0,'lead',ARRAY[pg_temp.id(70)],'running',
   'lee','{}','{}','explicit','manual' FROM (VALUES(98100),(98200)) v(n);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
  run_version,root_run_id,parent_run_id,depth,agent_path,agent_refs,status,started_by,
  started_by_roles,limits,mode,driver)
 SELECT organization,pg_temp.id(n),session_id,pg_temp.id(72),'child','v1',
   pg_temp.id(n+20),root_run_id,id,depth+1,'lead/child',array_append(agent_refs,pg_temp.id(72)),
   'running',started_by,started_by_roles,limits,mode,driver
 FROM agent_lock_worker('red',pg_temp.id(98100),pg_temp.id(401),1)
 CROSS JOIN (VALUES(98101),(98102)) v(n);
INSERT INTO agent_budgets(organization,id,scope,amount,unit,spend_mode) VALUES
 ('red',pg_temp.id(98001),'tree',1250,'microdollars','reservation'),
 ('red',pg_temp.id(98002),'organization',1250,'microdollars','reported_spend');
COMMIT;
