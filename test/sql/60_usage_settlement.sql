BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by) VALUES('red',pg_temp.id(48001),'lee');
INSERT INTO agent_run_trees(organization,root_run_id,generation) VALUES('red',pg_temp.id(48000),0);
SELECT agent_claim_tree('red',pg_temp.id(48000),pg_temp.id(3031),9007199254740993);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(48000),pg_temp.id(48001),agent_ref,agent_name,definition_version,
    pg_temp.id(48002),pg_temp.id(48000),0,agent_path,agent_refs,'running',started_by,started_by_roles,
    limits,mode,driver FROM agent_runs WHERE organization='red' AND id=pg_temp.id(30000);
INSERT INTO agent_budgets(organization,id,scope,amount,unit,spend_mode)
 SELECT organization,pg_temp.id(48030),scope,amount,unit,spend_mode FROM agent_budgets WHERE id=pg_temp.id(41100)
 UNION ALL
 SELECT organization,pg_temp.id(48031),scope,amount,'credits',spend_mode FROM agent_budgets WHERE id=pg_temp.id(41102);
SELECT FROM agent_start_step('red',pg_temp.id(48000),pg_temp.id(3031),1,'model_call',NULL,NULL,pg_temp.id(48004),
  ARRAY[ROW(pg_temp.id(48010),'source','initial')::agent_billable_dispatch]);
SELECT agent_admit_budgets('red',pg_temp.id(48010),pg_temp.id(3031),1,'catalog',
  ARRAY(SELECT ROW(id,scope,amount,unit,spend_mode,amount,
    CASE WHEN unit='credits' THEN 'credits-v2' END)::agent_budget_charge
    FROM agent_budgets WHERE id IN (pg_temp.id(48030),pg_temp.id(48031))));
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT FROM agent_control_run(
  ROW('red',pg_temp.id(48000),pg_temp.id(48002),'cancel',pg_temp.id(30090)),
  ROW(pg_current_xact_id(),ROW('red','lee',NULL,'{}')::agent_respondent,
    ROW('red',pg_temp.id(48000),pg_temp.id(48002),'cancel',pg_temp.id(30090))::agent_control_request,
    'allow',pg_temp.id(30091)),pg_temp.id(3031),1,pg_temp.id(48005),pg_temp.id(48006));
UPDATE agent_run_trees SET lease_until=clock_timestamp() WHERE root_run_id=pg_temp.id(48000);
SELECT agent_claim_tree('red',pg_temp.id(48000),pg_temp.id(3032),9007199254740993);
COMMIT;
