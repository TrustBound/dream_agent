-- Two helpers use the same provider call ID. The lead, their shared feed
-- and both private journals survive the loss of the originating driver.
BEGIN;
SET LOCAL ROLE fixture_writer;
SET LOCAL dream_agent.organization='red';
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  VALUES('red',pg_temp.id(13001),'lee','shared');
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(13000),pg_temp.id(401),2,lease_until FROM agent_run_trees
    WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
  SELECT organization,pg_temp.id(13000),pg_temp.id(13001),agent_ref,agent_name,definition_version,
    pg_temp.id(13002),pg_temp.id(13000),0,agent_path,agent_refs,'running',started_by,started_by_roles,
    limits,mode,driver FROM agent_runs WHERE organization='red' AND id=pg_temp.id(8200);
INSERT INTO agent_feeds(organization,id,root_run_id)
  VALUES('red',pg_temp.id(13004),pg_temp.id(13000));

CREATE FUNCTION pg_temp.start_researcher(child integer) RETURNS void LANGUAGE plpgsql AS $test$
BEGIN
    PERFORM agent_start_background_helper('red',pg_temp.id(13000),pg_temp.id(401),2,pg_temp.id(13002),
      ROW(pg_temp.id(child),pg_temp.id(child+1),pg_temp.id(child+2),pg_temp.id(72),
        CASE child WHEN 13100 THEN 'researcher-1' ELSE 'researcher-2' END,
        'v2','shared',pg_temp.id(child+3))::agent_helper_start,pg_temp.id(child+4));
END
$test$;
CREATE FUNCTION pg_temp.ask_as_researcher(child integer) RETURNS void LANGUAGE plpgsql AS $test$
DECLARE
    position bigint;
BEGIN
    SELECT parent_sequence INTO STRICT position FROM agent_helper_steps
      WHERE child_id=pg_temp.id(child) AND kind='agent_spawned';
    PERFORM agent_finish_step('red',pg_temp.id(13000),pg_temp.id(401),2,position,NULL,'{}','{}','{}','{}');
    PERFORM agent_finish_step('red',pg_temp.id(child),pg_temp.id(401),2,1,NULL,'{}','{}','{}','{}');
    PERFORM agent_open_decision('red',pg_temp.id(child),pg_temp.id(401),2,
      pg_temp.id(child+2),pg_temp.id(child+5),
      ROW(pg_temp.id(child+6),pg_temp.id(child+7),'question','same-call',pg_temp.id(child+8),
        NULL,NULL,NULL,'analyst',NULL,NULL,NULL,pg_temp.id(child+9))::agent_decision_proposal,'{}',
      ROW(pg_temp.id(child+10),pg_temp.id(13004),'lee',NULL)::agent_opening_event);
END
$test$;
-- Commit each new step before finishing it. The first parked researcher
-- makes its execution slot available to its sibling.
SELECT pg_temp.start_researcher(13100);
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.ask_as_researcher(13100);
SELECT pg_temp.start_researcher(13200);
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.ask_as_researcher(13200);
SELECT pg_temp.verify((agent_park_for_helpers('red',pg_temp.id(13000),pg_temp.id(401),2,
    pg_temp.id(13002),pg_temp.id(13003))).status='waiting','the lead parks for outstanding reports');
COMMIT;

BEGIN;
SET LOCAL ROLE fixture_writer;
SET LOCAL dream_agent.organization='red';
DO $test$
DECLARE
  caller agent_respondent := ('red','pat',NULL,ARRAY[]::uuid[]);
  answer agent_reviewed_answer := (pg_temp.id(13206),pg_temp.id(13207),NULL,NULL,'answered',pg_temp.id(13211),NULL);
  basis agent_answer_authority;
BEGIN
  PERFORM agent_lock_decision('red',answer.decision_id);
  basis := ROW(pg_current_xact_id(),caller,ARRAY['analyst'],pg_temp.id(13212),
    answer.reviewed_version,answer,NULL,NULL,NULL,NULL,'allow')::agent_answer_authority;
  PERFORM pg_temp.verify((agent_save_answer(caller,answer,basis,pg_temp.id(13213),pg_temp.id(13004))).action='closed',
    'the current analyst closes the second helper question');
END
$test$;
COMMIT;
