BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  VALUES('red',pg_temp.id(38001),'lee','per_source');
INSERT INTO agent_run_trees(organization,root_run_id,generation)
  VALUES('red',pg_temp.id(38000),0);
SELECT agent_claim_tree('red',pg_temp.id(38000),pg_temp.id(38003),9007199254740993);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(38000),pg_temp.id(38001),pg_temp.id(38004),'worker','v1',
    pg_temp.id(38002),pg_temp.id(38000),0,agent_path,ARRAY[pg_temp.id(38004)],'running',
    started_by,started_by_roles,limits,mode,driver FROM agent_runs
    WHERE organization='red' AND id=pg_temp.id(8100);
SELECT agent_save_speaker('red',pg_temp.id(38000),pg_temp.id(38003),1,pg_temp.id(38002),NULL);
SELECT agent_accept_input('red',pg_temp.id(38001),pg_temp.id(38010),pg_temp.id(38011));
SELECT agent_accept_input('red',pg_temp.id(38001),pg_temp.id(38020),pg_temp.id(38021));
SELECT agent_record_processing('red',pg_temp.id(38001),2,'started');
SELECT agent_accept_input('red',pg_temp.id(38001),pg_temp.id(38010),pg_temp.id(38012));
CREATE TEMP TABLE old_proof AS SELECT ROW(pg_current_xact_id(),
  ROW('red','sam',NULL,'{}')::agent_respondent,pg_temp.id(38001),pg_temp.id(38030),true)::agent_session_authority AS proof;
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT * FROM agent_load_session_request(ROW('red','sam',NULL,'{}')::agent_respondent,
  pg_temp.id(38001),(SELECT proof FROM old_proof))$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_save_speaker('red',pg_temp.id(38000),pg_temp.id(38003),1,
  pg_temp.id(38002),NULL)$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_save_speaker('red',pg_temp.id(38000),pg_temp.id(38003),1,
  pg_temp.id(38006),pg_temp.id(38004))$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_save_speaker('red',pg_temp.id(38000),pg_temp.id(38003),0,
  pg_temp.id(38002),pg_temp.id(38004))$q$,'55000');
UPDATE agent_runs SET agent_ref=pg_temp.id(38005),run_version=pg_temp.id(38006) WHERE id=pg_temp.id(38000);
SELECT agent_save_speaker('red',pg_temp.id(38000),pg_temp.id(38003),1,pg_temp.id(38006),pg_temp.id(38004));
ROLLBACK;
