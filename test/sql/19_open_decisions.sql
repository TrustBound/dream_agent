SET ROLE fixture_writer;
SET dream_agent.organization='red';
BEGIN;
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  SELECT 'red',pg_temp.id(n),'lee','shared' FROM unnest(ARRAY[9101,9111]) n;
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(9100),owner,generation,lease_until
  FROM agent_run_trees WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,parent_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
  SELECT organization,pg_temp.id(n),pg_temp.id(n+1),agent_ref,agent_name,definition_version,
    pg_temp.id(n+2),pg_temp.id(9100),CASE n WHEN 9110 THEN pg_temp.id(9100) END,depth,agent_path,
    agent_refs,'running',started_by,started_by_roles,limits,mode,driver FROM agent_runs
    CROSS JOIN unnest(ARRAY[9100,9110]) n
    WHERE organization='red' AND id=pg_temp.id(n-900);
INSERT INTO agent_feeds(organization,id,root_run_id)
  VALUES('red',pg_temp.id(9119),pg_temp.id(9100)),('red',pg_temp.id(9118),pg_temp.id(8200));
COMMIT;

CREATE FUNCTION pg_temp.proposal(details integer) RETURNS agent_decision_proposal LANGUAGE sql AS $$
 SELECT ROW(pg_temp.id(9120),pg_temp.id(9121),'approval','provider-call',pg_temp.id(9122),
   pg_temp.id(9123),pg_temp.id(9124),pg_temp.id(details),NULL,'review','v2',NULL,pg_temp.id(9126))
   ::agent_decision_proposal
$$;
CREATE FUNCTION pg_temp.schedule() RETURNS agent_decision_timer[] LANGUAGE sql AS $$
 SELECT ARRAY[ROW(pg_temp.id(9127),'remind',NULL,'2026-12-02 09:00:00+00')::agent_decision_timer,
   ROW(pg_temp.id(9128),'escalate',pg_temp.id(9130),'2026-12-02 10:00:00+00')::agent_decision_timer]
$$;
CREATE FUNCTION pg_temp.propose(claim bigint,version integer,following integer,
    proposal agent_decision_proposal,timers agent_decision_timer[],feed integer)
RETURNS agent_decisions LANGUAGE sql AS $$
 SELECT agent_open_decision('red',pg_temp.id(9110),pg_temp.id(401),claim,
   pg_temp.id(version),pg_temp.id(following),proposal,timers,
   ROW(pg_temp.id(9129),pg_temp.id(feed),'lee',NULL)::agent_opening_event)
$$;
CREATE FUNCTION pg_temp.review() RETURNS agent_decisions LANGUAGE sql AS $$
 SELECT pg_temp.propose(2,9112,9113,pg_temp.proposal(9125),pg_temp.schedule(),9119)
$$;
CREATE FUNCTION pg_temp.is_original() RETURNS boolean LANGUAGE sql AS $$
 SELECT (SELECT run_version=pg_temp.id(9112) AND status='running' FROM agent_runs
         WHERE organization='red' AND id=pg_temp.id(9110))
   AND NOT EXISTS(SELECT FROM agent_decisions WHERE id=pg_temp.id(9120))
   AND NOT EXISTS(SELECT FROM agent_action_revisions WHERE action_ref=pg_temp.id(9123))
   AND NOT EXISTS(SELECT FROM agent_decision_records WHERE decision_id=pg_temp.id(9120))
   AND NOT EXISTS(SELECT FROM agent_steps WHERE run_id=pg_temp.id(9110))
   AND NOT EXISTS(SELECT FROM agent_timers WHERE run_id=pg_temp.id(9110))
   AND NOT EXISTS(SELECT FROM agent_audit WHERE run_id=pg_temp.id(9110))
   AND NOT EXISTS(SELECT FROM agent_feed_entries WHERE run_id=pg_temp.id(9110))
$$;

BEGIN;
SELECT FROM pg_temp.review();
ROLLBACK;
SELECT pg_temp.verify(pg_temp.is_original(),'explicit rollback removes all opening effects');

BEGIN;
SET LOCAL dream_agent.organization='blue';
SELECT pg_temp.reject('SELECT pg_temp.review()','55000');
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.reject('SELECT pg_temp.propose(1,9112,9113,pg_temp.proposal(9125),pg_temp.schedule(),9119)','55000');
SELECT pg_temp.reject('SELECT pg_temp.propose(2,9110,9113,pg_temp.proposal(9125),pg_temp.schedule(),9119)','55000');
SELECT pg_temp.reject('SELECT pg_temp.propose(2,9112,9112,pg_temp.proposal(9125),pg_temp.schedule(),9119)','55000');
SELECT pg_temp.reject('SELECT pg_temp.propose(2,9112,9113,pg_temp.proposal(NULL),pg_temp.schedule(),9119)','22023');
SELECT pg_temp.reject('SELECT pg_temp.propose(2,9112,9113,pg_temp.proposal(9125),NULL,9119)','22023');
SELECT pg_temp.reject('SELECT pg_temp.propose(2,9112,9113,pg_temp.proposal(9125),
  pg_temp.schedule()||pg_temp.schedule(),9119)','23505');
SELECT pg_temp.verify(pg_temp.is_original(),'a duplicate timer rolls back every write');
DO $test$
DECLARE
  altered agent_decision_proposal := pg_temp.proposal(9125);
BEGIN
  altered.answered_by_role := 'manager';
  PERFORM pg_temp.propose(2,9112,9113,altered,pg_temp.schedule(),9119);
  RAISE EXCEPTION 'Two reviewer bindings were accepted';
EXCEPTION WHEN check_violation THEN NULL;
END
$test$;
SELECT pg_temp.verify(pg_temp.is_original(),'conflicting reviewer bindings cannot open a decision');
-- The feed check is last. Failure must undo the parked run and its audit.
SELECT pg_temp.reject('SELECT pg_temp.propose(2,9112,9113,pg_temp.proposal(9125),pg_temp.schedule(),9118)','23503');
SELECT pg_temp.verify(pg_temp.is_original(),'a feed on another tree leaves no trace of the rejected opening');
COMMIT;

BEGIN;
INSERT INTO agent_action_revisions(organization,action_ref,revision,details_ref)
  VALUES('red',pg_temp.id(9123),pg_temp.id(9124),pg_temp.id(9125));
SELECT pg_temp.reject('SELECT pg_temp.propose(2,9112,9113,pg_temp.proposal(9131),pg_temp.schedule(),9119)','23514');
SELECT pg_temp.verify((pg_temp.review()).version=pg_temp.id(9121),
  'a proposal can bind an existing immutable action with matching details');
SELECT pg_temp.reject('SELECT pg_temp.review()','55000');
COMMIT;

-- The lead uses a role and an empty timer list on the same combined feed.
-- Its local step position may equal the child's.
BEGIN;
SELECT FROM agent_open_decision('red',pg_temp.id(9100),pg_temp.id(401),2,
  pg_temp.id(9102),pg_temp.id(9103),
  ROW(pg_temp.id(9140),pg_temp.id(9141),'question',NULL,pg_temp.id(9142),NULL,NULL,NULL,
      'editor',NULL,NULL,'lee',pg_temp.id(9143))::agent_decision_proposal,
  '{}',ROW(pg_temp.id(9144),pg_temp.id(9119),'lee',NULL)::agent_opening_event);
COMMIT;
RESET dream_agent.organization;
RESET ROLE;
