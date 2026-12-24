-- These answers were committed before the upgrade, without a listener.
SET ROLE fixture_writer;
SET dream_agent.organization='red';
BEGIN;
SELECT pg_temp.verify((SELECT (snapshot).status='waiting' AND cardinality(candidates)=1
    AND (candidates[1]).trigger_id=pg_temp.id(9230)
    FROM agent_recovery_sources('red',pg_temp.id(9200))),
  'a new connection finds the original answer without a notification');
UPDATE agent_wakeups SET disposition='claimed',claimed_generation=2
  WHERE organization='red' AND trigger_id=pg_temp.id(9230);
UPDATE agent_run_trees SET owner=pg_temp.id(402),generation=3
  WHERE organization='red' AND root_run_id IN (pg_temp.id(9200),pg_temp.id(9300),pg_temp.id(9500));
COMMIT;

CREATE FUNCTION pg_temp.take_answer(n integer,expected integer,successor integer,event_key integer,clear boolean)
RETURNS agent_decisions LANGUAGE sql AS $$
  SELECT agent_take_decision_answer('red',pg_temp.id(n),pg_temp.id(402),3,
    pg_temp.id(expected),pg_temp.id(successor),pg_temp.id(event_key),clear)
$$;
BEGIN;
SELECT pg_temp.reject($q$SELECT agent_take_decision_answer('red',pg_temp.id(9200),pg_temp.id(401),2,
    pg_temp.id(9203),pg_temp.id(9232),pg_temp.id(9230),true)$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_take_decision_answer('red',pg_temp.id(9200),pg_temp.id(402),2,
    pg_temp.id(9203),pg_temp.id(9232),pg_temp.id(9230),true)$q$,'55000');
SET LOCAL dream_agent.organization='blue';
SELECT pg_temp.reject('SELECT pg_temp.take_answer(9200,9203,9232,9230,true)','55000');
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.reject('SELECT pg_temp.take_answer(9200,9202,9232,9230,true)','55000');
SELECT pg_temp.reject('SELECT pg_temp.take_answer(9200,9203,9203,9230,true)','55000');
SELECT pg_temp.reject('SELECT pg_temp.take_answer(9200,9203,NULL,9230,true)','55000');
SELECT pg_temp.reject('SELECT pg_temp.take_answer(9200,9203,9232,9230,NULL)','55000');
SELECT pg_temp.reject('SELECT pg_temp.take_answer(9200,9203,9202,9230,true)','23514');
SELECT pg_temp.verify(pg_temp.take_answer(9200,9203,9232,9325,true) IS NULL,
  'an answer for another run cannot advance the pending question');
SELECT agent_enqueue_wakeup('red',ROW(pg_temp.id(9231),pg_temp.id(9200),'decision.closed')::agent_work_target,
  pg_temp.id(9200),now());
SELECT pg_temp.verify(pg_temp.take_answer(9200,9203,9232,9231,true) IS NULL,
  'a refusal with a misleading trigger cannot resolve a question');
SELECT pg_temp.verify((pg_temp.take_answer(9200,9203,9232,9230,true)).answer_ref=pg_temp.id(9216),
  'a current owner can take work left claimed by an earlier generation');
ROLLBACK;

BEGIN;
SELECT pg_temp.verify((SELECT state='started' AND result_ref IS NULL FROM agent_steps WHERE run_id=pg_temp.id(9200))
    AND (SELECT disposition='claimed' AND claimed_generation=2 FROM agent_wakeups WHERE trigger_id=pg_temp.id(9230))
    AND (SELECT status='waiting' AND run_version=pg_temp.id(9203) FROM agent_runs WHERE id=pg_temp.id(9200)),
  'rollback restores the pending position, wake-up and run together');
SELECT pg_temp.verify((pg_temp.take_answer(9200,9203,9232,9230,true)).outcome='answered',
  'the manual answer is still available');
SELECT pg_temp.verify((pg_temp.take_answer(9500,9503,9523,9522,false)).outcome='denied',
  'a denial is a resolution while an unrelated wait remains parked');
COMMIT;

-- Exercise the existing execution-only capacity setting with both slots busy.
BEGIN;
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  SELECT 'red',pg_temp.id(n+1),'lee','shared' FROM unnest(ARRAY[9350,9360]) n;
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,run_version,
    root_run_id,parent_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(n),pg_temp.id(n+1),agent_ref,agent_name,definition_version,pg_temp.id(n+2),
    root_run_id,id,1,agent_path,agent_refs,'running',started_by,started_by_roles,limits,mode,driver
    FROM agent_runs CROSS JOIN unnest(ARRAY[9350,9360]) n WHERE id=pg_temp.id(9300);
SELECT pg_temp.reject('SELECT pg_temp.take_answer(9300,9303,9327,9325,true)','23514');
SELECT pg_temp.verify((SELECT state='started' FROM agent_steps WHERE run_id=pg_temp.id(9300))
    AND (SELECT disposition='ready' FROM agent_wakeups WHERE trigger_id=pg_temp.id(9325)),
  'failed admission preserves the answer and pending step');
ROLLBACK;

-- A second question in the same batch has the same absent provider call ID.
BEGIN;
SELECT FROM agent_open_decision('red',pg_temp.id(9300),pg_temp.id(402),3,pg_temp.id(9303),pg_temp.id(9330),
  ROW(pg_temp.id(9331),pg_temp.id(9332),'question',NULL,pg_temp.id(9333),NULL,NULL,NULL,
    'reviewer',NULL,NULL,NULL,pg_temp.id(9334))::agent_decision_proposal,'{}',
  ROW(pg_temp.id(9335),pg_temp.id(9304),'creator',NULL)::agent_opening_event);
SELECT pg_temp.verify((pg_temp.take_answer(9300,9330,9336,9325,true)).action_ref=pg_temp.id(9308),
  'the approval belongs to the first decision');
SELECT pg_temp.verify((SELECT status='waiting' AND run_version=pg_temp.id(9336) FROM agent_runs WHERE id=pg_temp.id(9300))
    AND (SELECT array_agg(state ORDER BY sequence)=ARRAY['finished','started']
      FROM agent_steps WHERE run_id=pg_temp.id(9300)),
  'another open question keeps the batch parked');
COMMIT;

BEGIN;
DO $test$
DECLARE
  person agent_respondent := ROW('red','lee',NULL,ARRAY[]::uuid[]);
  reply agent_reviewed_answer := ROW(pg_temp.id(9331),pg_temp.id(9332),NULL,NULL,'answered',pg_temp.id(9337),NULL);
  basis agent_answer_authority := ROW(pg_current_xact_id(),person,ARRAY['reviewer'],pg_temp.id(9338),
    pg_temp.id(9332),reply,NULL,NULL,NULL,NULL,'allow');
BEGIN
  PERFORM pg_temp.verify((agent_save_answer(person,reply,basis,pg_temp.id(9339),pg_temp.id(9304))).action='closed',
    'the remaining question closes');
  PERFORM pg_temp.verify(pg_temp.take_answer(9300,9336,9340,9339,true) IS NULL,
    'an uncommitted answer cannot be consumed');
END
$test$;
COMMIT;
RESET dream_agent.organization;
RESET ROLE;
