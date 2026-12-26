SET ROLE fixture_migrator;
SELECT pg_temp.verify(row_security_active('agent_mcp_inputs') AND
  row_security_active('agent_mcp_questions') AND row_security_active('agent_mcp_continuations'),
  'input, decision and claim rows enforce organization scope on the owner');
GRANT SELECT,INSERT ON agent_mcp_inputs,agent_mcp_questions,agent_mcp_continuations TO fixture_writer;
RESET ROLE;
SET ROLE fixture_writer;

BEGIN;
SELECT agent_use_organization('red');
INSERT INTO agent_content_bodies VALUES
  ('red',pg_temp.id(92010),'lookup York'),('red',pg_temp.id(92011),'{"requestState":"Ab+c/=  0007"}'),
  ('red',pg_temp.id(92012),'form'),('red',pg_temp.id(92013),'url'),
  ('red',pg_temp.id(92014),'Lee'),('red',pg_temp.id(92015),'accepted'),
  ('red',pg_temp.id(92016),'wire 9'),('red',pg_temp.id(92017),'second state'),
  ('red',pg_temp.id(92018),'wire 10');
INSERT INTO agent_action_revisions VALUES('red',pg_temp.id(92020),pg_temp.id(92021),pg_temp.id(92010));
INSERT INTO agent_sessions(organization,id,created_by) VALUES('red',pg_temp.id(92001),'lee');
INSERT INTO agent_run_trees(organization,root_run_id,generation) VALUES('red',pg_temp.id(92000),0);
SELECT agent_claim_tree('red',pg_temp.id(92000),pg_temp.id(92003),9007199254740993);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
  run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(92000),pg_temp.id(92001),pg_temp.id(92004),'worker','v1',
    pg_temp.id(92002),pg_temp.id(92000),0,agent_path,ARRAY[pg_temp.id(92004)],'running',
    started_by,started_by_roles,limits,mode,'automatic' FROM agent_runs
    WHERE organization='red' AND id=pg_temp.id(8100);
INSERT INTO agent_feeds(organization,id,root_run_id) VALUES('red',pg_temp.id(92005),pg_temp.id(92000));
SELECT agent_start_action_attempt('red',pg_temp.id(92000),pg_temp.id(92003),1,pg_temp.id(92002),
    pg_temp.id(92020),pg_temp.id(92021),pg_temp.id(92010),pg_temp.id(92022),'same call');
COMMIT;

CREATE FUNCTION pg_temp.open_input(n integer, prior integer) RETURNS agent_decisions LANGUAGE sql AS $$
  SELECT agent_open_decision('red',pg_temp.id(92000),pg_temp.id(92003),1,pg_temp.id(prior),pg_temp.id(92030+n),
    ROW(pg_temp.id(92040+n),pg_temp.id(92050+n),'question','same call',pg_temp.id(92012+n),
        pg_temp.id(92020),pg_temp.id(92021),pg_temp.id(92010),'reader',NULL,NULL,NULL,pg_temp.id(92060+n)),
    '{}',ROW(pg_temp.id(92070+n),pg_temp.id(92005),'lee',NULL))
$$;
CREATE FUNCTION pg_temp.bind_inputs(keys uuid[]) RETURNS void LANGUAGE sql AS $$
  SELECT agent_save_mcp_inputs('red',pg_temp.id(92000),pg_temp.id(92003),1,pg_temp.id(92031),pg_temp.id(92022),
    pg_temp.id(92023),pg_temp.id(92024),pg_temp.id(92011),NULL,keys)
$$;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.open_input(0,92002);
SELECT pg_temp.open_input(1,92030);
SELECT pg_temp.reject('SELECT pg_temp.bind_inputs(NULL)','22023');
SELECT pg_temp.reject('SELECT pg_temp.bind_inputs(ARRAY[pg_temp.id(92040),pg_temp.id(92088)])','55000');
SELECT pg_temp.reject('SELECT pg_temp.bind_inputs(ARRAY[pg_temp.id(92040),pg_temp.id(92040)])','23505');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_mcp_inputs),'a bad group leaves no partial inputs');
SELECT pg_temp.bind_inputs(ARRAY[pg_temp.id(92040),pg_temp.id(92041)]);
SELECT pg_temp.reject('SELECT pg_temp.bind_inputs(ARRAY[pg_temp.id(92040),pg_temp.id(92041)])','23505');
COMMIT;

CREATE FUNCTION pg_temp.input_answer(n integer) RETURNS agent_decision_records LANGUAGE plpgsql AS $$
DECLARE
  person agent_respondent := ROW('red','lee',NULL,ARRAY[pg_temp.id(92004)]);
  reply agent_reviewed_answer := ROW(pg_temp.id(92040+n),pg_temp.id(92050+n),pg_temp.id(92020),
      pg_temp.id(92021),'answered',pg_temp.id(92014+n),NULL);
  basis agent_answer_authority := ROW(pg_current_xact_id(),person,ARRAY['reader'],pg_temp.id(92080+n),
      pg_temp.id(92050+n),reply,NULL,NULL,NULL,NULL,'allow');
BEGIN
  RETURN agent_save_answer(person,reply,basis,pg_temp.id(92090+n),pg_temp.id(92005));
END
$$;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((pg_temp.input_answer(0)).action='closed','form response commits');
SELECT pg_temp.verify((pg_temp.input_answer(1)).action='closed','browser acknowledgement commits');
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
UPDATE agent_run_trees SET owner=pg_temp.id(92006),generation=2
  WHERE organization='red' AND root_run_id=pg_temp.id(92000);
SELECT agent_take_decision_answer('red',pg_temp.id(92000),pg_temp.id(92006),2,pg_temp.id(92031),
  pg_temp.id(92032),pg_temp.id(92091),true);
SELECT agent_take_decision_answer('red',pg_temp.id(92000),pg_temp.id(92006),2,pg_temp.id(92032),
  pg_temp.id(92033),pg_temp.id(92090),true);
COMMIT;

CREATE FUNCTION pg_temp.input_receipt(n integer,version_id integer) RETURNS agent_mcp_answer LANGUAGE sql AS $$
  SELECT ROW(pg_temp.id(92040+n),pg_temp.id(version_id),pg_temp.id(92014+n))::agent_mcp_answer
$$;
CREATE FUNCTION pg_temp.claim_inputs(replies agent_mcp_answer[], generation_id bigint) RETURNS boolean LANGUAGE sql AS $$
  SELECT agent_claim_mcp_continuation('red',pg_temp.id(92000),pg_temp.id(92006),generation_id,pg_temp.id(92033),
    pg_temp.id(92022),pg_temp.id(92023),pg_temp.id(92024),pg_temp.id(92011),replies,pg_temp.id(92016))
$$;
CREATE FUNCTION pg_temp.complete_replies() RETURNS agent_mcp_answer[] LANGUAGE sql AS $$
  SELECT ARRAY[pg_temp.input_receipt(0,92050),pg_temp.input_receipt(1,92051)]
$$;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject('SELECT pg_temp.claim_inputs(pg_temp.complete_replies(),1)','55000');
SELECT pg_temp.reject('SELECT pg_temp.claim_inputs(ARRAY[pg_temp.input_receipt(0,92050)],2)','55000');
SELECT pg_temp.reject('SELECT pg_temp.claim_inputs(ARRAY[pg_temp.input_receipt(0,92050),pg_temp.input_receipt(0,92050)],2)','55000');
SELECT pg_temp.reject('SELECT pg_temp.claim_inputs(ARRAY[pg_temp.input_receipt(0,92050),pg_temp.input_receipt(1,92050)],2)','55000');
SELECT pg_temp.reject('SELECT pg_temp.claim_inputs(ARRAY[pg_temp.input_receipt(0,92050),pg_temp.input_receipt(2,92051)],2)','55000');
SAVEPOINT removed;
DELETE FROM agent_content_bodies WHERE reference=pg_temp.id(92014);
SELECT pg_temp.reject('SELECT pg_temp.claim_inputs(pg_temp.complete_replies(),2)','55000');
ROLLBACK TO removed;
SELECT pg_temp.verify(pg_temp.claim_inputs(pg_temp.complete_replies(),2),'complete current answers allow admission');
ROLLBACK;
BEGIN;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_mcp_inputs) AND NOT EXISTS(SELECT FROM agent_mcp_questions)
  AND NOT EXISTS(SELECT FROM agent_mcp_continuations),'unrelated organizations cannot see any of the exchange');
COMMIT;
RESET ROLE;
