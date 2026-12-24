SET ROLE fixture_writer;
SET dream_agent.organization='red';
BEGIN;
SELECT pg_temp.verify((SELECT assigned_to='sam' AND version=pg_temp.id(10117) AND status='open'
    AND answered_by_role='reviewer' AND action_ref=pg_temp.id(10108) AND revision=pg_temp.id(10109)
    FROM agent_decisions WHERE id=pg_temp.id(10105))
  AND (SELECT previous_assignee='lee' AND requested_assignee='sam' AND reviewed_version=pg_temp.id(10106)
    AND effective_version=pg_temp.id(10117) AND actor='manager' AND detail_ref=pg_temp.id(10115)
    AND authority_ref=pg_temp.id(10116) FROM agent_decision_records WHERE id=pg_temp.id(10125))
  AND (SELECT opened_assignee='lee' FROM agent_decision_records WHERE id=pg_temp.id(10114)),
  'the new version keeps the original reviewer, requested target, reason, authority and exact revision');
SELECT pg_temp.verify((SELECT event='decision.reassigned' AND actor='manager' AND detail_ref=pg_temp.id(10116)
    FROM agent_audit WHERE id=pg_temp.id(10125))
  AND (SELECT event='decision.reassigned' AND position=2 AND visibility='public' AND payload_ref IS NULL
    AND provenance_ref=pg_temp.id(10105) FROM agent_feed_entries WHERE event_id=pg_temp.id(10125))
  AND (SELECT (pending_timers[1]).id=pg_temp.id(10118) AND cardinality(pending_timers)=1
    AND cardinality(candidates)=0 AND (snapshot).status='waiting'
    FROM agent_recovery_sources('red',pg_temp.id(10100))),
  'the current timeline replaces old eligibility while the decision remains parked');
SELECT pg_temp.verify(agent_fire_decision_timer('red',pg_temp.id(10112),'2030-01-01 03:00+00',
    pg_temp.id(10127),NULL) IS NULL,'the old timer cannot overwrite the assignment');
COMMIT;

CREATE FUNCTION pg_temp.submit(person text,roles text[],view integer,verdict text,entry integer)
RETURNS agent_decision_records LANGUAGE plpgsql AS $body$
DECLARE
  caller agent_respondent := ROW('red',person,NULL,ARRAY[]::uuid[]);
  submission agent_reviewed_answer := ROW(pg_temp.id(10105),pg_temp.id(view),pg_temp.id(10108),
    pg_temp.id(10109),'approved',NULL,NULL);
  pending agent_decisions;
  proof agent_answer_authority;
BEGIN
  pending := agent_lock_decision('red',submission.decision_id);
  proof := ROW(pg_current_xact_id(),caller,roles,pg_temp.id(10128),pending.version,submission,
    NULL,NULL,NULL,NULL,verdict);
  RETURN agent_save_answer(caller,submission,proof,pg_temp.id(entry),pg_temp.id(10104));
END
$body$;
BEGIN;
SELECT pg_temp.verify((pg_temp.submit('lee',ARRAY['reviewer'],10106,'allow_prior_view',10130)).refusal='not_assignee',
  'old screen permission cannot restore the former assignment');
SELECT pg_temp.verify((pg_temp.submit('sam',ARRAY['former'],10117,'allow',10131)).refusal='role_missing',
  'the new assignment grants no role');
SELECT pg_temp.verify((pg_temp.submit('sam',ARRAY['reviewer'],10106,'allow',10132)).refusal='changed',
  'a current-only policy requires a fresh screen');
SELECT pg_temp.verify((pg_temp.submit('sam',ARRAY['reviewer'],10106,'allow_prior_view',10133)).action='closed',
  'policy can accept the prior screen only with current eligibility and an unchanged action');
SELECT pg_temp.verify((SELECT closed_by='sam' AND outcome='approved' FROM agent_decisions WHERE id=pg_temp.id(10105))
    AND (SELECT count(*)=1 AND bool_and(trigger_id=pg_temp.id(10133)) FROM agent_wakeups WHERE target_id=pg_temp.id(10100)),
  'only the winning response schedules consumption');
COMMIT;
RESET dream_agent.organization;
RESET ROLE;
\echo Verified authorized reassignment, original assignment, tentative transfer rollback and old screens
