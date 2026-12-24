SET ROLE fixture_writer;
SET dream_agent.organization='red';
BEGIN;
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  VALUES ('red',pg_temp.id(10101),'lee','shared');
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(10100),owner,generation,lease_until
  FROM agent_run_trees WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
  SELECT organization,pg_temp.id(10100),pg_temp.id(10101),agent_ref,agent_name,definition_version,
    pg_temp.id(10102),pg_temp.id(10100),0,agent_path,agent_refs,'running',started_by,started_by_roles,
    limits,mode,driver FROM agent_runs WHERE organization='red' AND id=pg_temp.id(8200);
INSERT INTO agent_feeds(organization,id,root_run_id) VALUES('red',pg_temp.id(10104),pg_temp.id(10100));
SELECT FROM agent_open_decision('red',pg_temp.id(10100),pg_temp.id(401),2,
  pg_temp.id(10102),pg_temp.id(10103),ROW(pg_temp.id(10105),pg_temp.id(10106),'approval',
  NULL,pg_temp.id(10107),pg_temp.id(10108),pg_temp.id(10109),pg_temp.id(10110),
  'reviewer',NULL,NULL,'lee',pg_temp.id(10111))::agent_decision_proposal,
  ARRAY[ROW(pg_temp.id(10112),'deny',pg_temp.id(10113),'2030-01-01 03:00+00')::agent_decision_timer],
  ROW(pg_temp.id(10114),pg_temp.id(10104),'creator',NULL)::agent_opening_event);
COMMIT;
CREATE FUNCTION pg_temp.transfer() RETURNS agent_reassignment_authority LANGUAGE sql AS $$
  SELECT ROW(pg_current_xact_id(),ROW('red','manager',NULL,ARRAY[]::uuid[])::agent_respondent,
    ROW(pg_temp.id(10105),pg_temp.id(10106),pg_temp.id(10108),pg_temp.id(10109),
      'sam',pg_temp.id(10115))::agent_reassignment,
    pg_temp.id(10116),pg_temp.id(10106),'lee','reviewer',NULL,NULL,'allow')::agent_reassignment_authority
$$;
CREATE FUNCTION pg_temp.save_transfer(basis agent_reassignment_authority,event_key integer)
RETURNS agent_decision_records LANGUAGE sql AS $$
  SELECT agent_reassign_decision(basis.actor,basis.request,basis,pg_temp.id(10117),
    ARRAY[ROW(pg_temp.id(10118),'deny',pg_temp.id(10113),'2030-01-01 03:00+00')::agent_decision_timer],
    pg_temp.id(event_key))
$$;
CREATE TEMPORARY TABLE previous_check AS SELECT pg_temp.transfer() AS basis;
BEGIN;
SET LOCAL dream_agent.organization='blue';
SELECT pg_temp.reject('SELECT pg_temp.save_transfer(pg_temp.transfer(),10119)','P0002');
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify((pg_temp.save_transfer(basis,10119)).refusal='authority_unavailable',
  'a prior check cannot authorize a new transaction') FROM previous_check;
DO $test$
DECLARE
  basis agent_reassignment_authority := pg_temp.transfer();
  change agent_reassignment := basis.request;
BEGIN
  change.assignee := 'other';
  PERFORM pg_temp.verify((agent_reassign_decision(basis.actor,change,basis,pg_temp.id(10117),'{}',
    pg_temp.id(10120))).refusal='authority_unavailable','a transfer cannot substitute a new recipient');
  change := basis.request;
  change.revision := pg_temp.id(10188);
  basis.request := change;
  PERFORM pg_temp.verify((pg_temp.save_transfer(basis,10121)).refusal='changed','the approved revision must match');
  basis := pg_temp.transfer();
  basis.verdict := 'denied';
  PERFORM pg_temp.verify((pg_temp.save_transfer(basis,10122)).refusal='authority_refused',
    'a manager label alone cannot authorize reassignment');
  basis := pg_temp.transfer();
  basis.current_assignee := 'old';
  PERFORM pg_temp.verify((pg_temp.save_transfer(basis,10123)).refusal='changed','recheck the current assignment');
  basis := pg_temp.transfer();
  change := basis.request;
  change.reason_ref := NULL;
  basis.request := change;
  PERFORM pg_temp.verify((pg_temp.save_transfer(basis,10124)).refusal='incomplete_reassignment',
    'an assignment change needs its reason');
END
$test$;
SELECT pg_temp.reject($q$SELECT agent_reassign_decision((pg_temp.transfer()).actor,(pg_temp.transfer()).request,
  pg_temp.transfer(),pg_temp.id(10106),'{}',pg_temp.id(10125))$q$,'22023');
SELECT pg_temp.verify((SELECT count(*)=6 FROM agent_decision_records
    WHERE decision_id=pg_temp.id(10105) AND action='refused')
  AND (SELECT count(*)=1 FROM agent_feed_entries WHERE feed_id=pg_temp.id(10104))
  AND (SELECT assigned_to='lee' AND version=pg_temp.id(10106) FROM agent_decisions WHERE id=pg_temp.id(10105)),
  'refusals leave the proposal unchanged and private');
COMMIT;
BEGIN;
SELECT FROM pg_temp.save_transfer(pg_temp.transfer(),10125);
ROLLBACK;
SELECT pg_temp.verify((SELECT assigned_to='lee' AND version=pg_temp.id(10106)
    FROM agent_decisions WHERE id=pg_temp.id(10105))
  AND NOT EXISTS(SELECT FROM agent_timers WHERE id=pg_temp.id(10118))
  AND NOT EXISTS(SELECT FROM agent_audit WHERE id=pg_temp.id(10125)),
  'rollback preserves original assignment, timers and history');
BEGIN;
SELECT pg_temp.verify((pg_temp.save_transfer(pg_temp.transfer(),10125)).action='reassigned',
  'an authorized change advances the assignment');
SELECT pg_temp.verify((pg_temp.save_transfer(pg_temp.transfer(),10126)).refusal='changed',
  'an earlier screen cannot replace the new assignment');
COMMIT;
RESET dream_agent.organization;
RESET ROLE;
