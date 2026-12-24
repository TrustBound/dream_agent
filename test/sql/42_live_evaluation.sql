SET ROLE fixture_migrator;
GRANT SELECT,INSERT ON agent_evaluations TO fixture_writer;
SELECT pg_temp.verify(row_security_active('agent_evaluations'),'score rows require organization scope');
RESET ROLE;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by) VALUES('red',pg_temp.id(32001),'lee');
INSERT INTO agent_run_trees(organization,root_run_id,generation)
  VALUES('red',pg_temp.id(32000),1);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(32000),pg_temp.id(32001),pg_temp.id(32003),'worker','v1',
    pg_temp.id(32002),pg_temp.id(32000),0,agent_path,ARRAY[pg_temp.id(32003)],'running',
    started_by,started_by_roles,limits,mode,driver FROM agent_runs
    WHERE organization='red' AND id=pg_temp.id(30000);
CREATE FUNCTION pg_temp.save_sample(v integer, pin text)
RETURNS void LANGUAGE sql AS $$
  INSERT INTO agent_evaluations(organization,id,run_id,run_version,agent_ref,definition_version,
      judge_ref,authority_ref,budget_ref,score_ref)
    VALUES('red',pg_temp.id(32010),pg_temp.id(32000),pg_temp.id(v),pg_temp.id(32003),pin,
      pg_temp.id(32011),pg_temp.id(32012),pg_temp.id(32013),pg_temp.id(32014))
$$;
SELECT pg_temp.reject($q$SELECT pg_temp.save_sample(32002,'v1')$q$,'55000');
UPDATE agent_runs SET status='finished',finished_at=now(),run_version=pg_temp.id(32004),
  outcome='{"status":"completed","output_ref":"protected"}' WHERE id=pg_temp.id(32000);
SELECT pg_temp.reject($q$SELECT pg_temp.save_sample(32002,'v1')$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.save_sample(32004,'v2')$q$,'55000');
SAVEPOINT before_score;
SELECT pg_temp.save_sample(32004,'v1');
ROLLBACK TO SAVEPOINT before_score;
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_evaluations),'score rolled back');
SELECT pg_temp.save_sample(32004,'v1');
SELECT pg_temp.reject($q$SELECT pg_temp.save_sample(32004,'v1')$q$,'23505');
COMMIT;
