-- No local timer state survives this connection change.
SET ROLE fixture_writer;
SET dream_agent.organization='red';
BEGIN;
SELECT pg_temp.verify((SELECT array_agg(id ORDER BY fire_at,id)=ARRAY[pg_temp.id(9720),pg_temp.id(9640)]
    FROM agent_pending_decision_timers('red') WHERE run_id IN (pg_temp.id(9600),pg_temp.id(9700)))
  AND (SELECT (pending_timers[1]).id=pg_temp.id(9640) AND cardinality(pending_timers)=1
    FROM agent_recovery_sources('red',pg_temp.id(9600))),
  'rebuild only unfired timers of the current versions after restart');
SELECT pg_temp.verify((SELECT timer_version=pg_temp.id(9606) AND effective_version=pg_temp.id(9651)
    AND escalated_role='manager' AND escalated_assignee='sam' AND timer_id=pg_temp.id(9621)
    FROM agent_decision_records WHERE id=pg_temp.id(9661)),
  'history preserves the old timer version and the new assignment');
SELECT pg_temp.verify(agent_fire_decision_timer('red',pg_temp.id(9622),'2030-01-01 03:00+00',
  pg_temp.id(9662),NULL) IS NULL,'a superseded deadline cannot close a new version');
SELECT pg_temp.verify((agent_fire_decision_timer('red',pg_temp.id(9640),'2030-01-01 03:00+00',
  pg_temp.id(9663),NULL)).requested_outcome='timed_out','fire the replacement denial on its own version');
SELECT pg_temp.verify((agent_fire_decision_timer('red',pg_temp.id(9720),'2030-01-01 03:00+00',
  pg_temp.id(9760),NULL)).requested_outcome='defaulted','a question can use its explicitly supplied fallback');
COMMIT;

BEGIN;
SELECT pg_temp.verify((SELECT array_agg(event ORDER BY position)=ARRAY[
       'decision.opened','decision.reminded','decision.escalated','decision.closed']
       AND bool_and(visibility='public' AND payload_ref IS NULL AND provenance_ref=pg_temp.id(9605))
       FROM agent_feed_entries WHERE feed_id=pg_temp.id(9604))
    AND (SELECT count(*)=3 AND bool_and(h.actor=a.actor AND h.at=a.at AND h.at=t.fired_at)
       FROM agent_decision_records h JOIN agent_audit a ON (h.organization,h.id)=(a.organization,a.id)
       JOIN agent_timers t ON h.timer_id=t.id WHERE h.decision_id=pg_temp.id(9605))
    AND (SELECT count(*)=1 AND bool_and(trigger_id=pg_temp.id(9663) AND cause='decision.closed')
      FROM agent_ready_wakeups() WHERE target_id=pg_temp.id(9600)),
  'each fired action retains its timer, history, scoped audit and safe feed while only the closure wakes');
SELECT pg_temp.verify((agent_take_decision_answer('red',pg_temp.id(9600),pg_temp.id(401),2,
    pg_temp.id(9603),pg_temp.id(9664),pg_temp.id(9663),true)).reason_ref=pg_temp.id(9650),
  'consume the timeout reason at the original decision step');
SELECT pg_temp.verify((agent_take_decision_answer('red',pg_temp.id(9700),pg_temp.id(401),2,
    pg_temp.id(9703),pg_temp.id(9761),pg_temp.id(9760),true)).answer_ref=pg_temp.id(9730),
  'consume the configured fallback only after commit');
SELECT pg_temp.verify(agent_fire_decision_timer('red',pg_temp.id(9720),'2030-01-01 03:00+00',
    pg_temp.id(9762),NULL) IS NULL,'a repeated delivery cannot repeat the closure');
COMMIT;
RESET dream_agent.organization;
RESET ROLE;
\echo Verified decision timers across restart, escalation, rollback, timeout and configured question answers
