SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify((SELECT closed_by='lee' AND status='closed' AND outcome='answered'
    AND answer_ref=pg_temp.id(9216) FROM agent_decisions WHERE id=pg_temp.id(9205))
  AND (SELECT agent_refs=ARRAY[pg_temp.id(91)] AND actor='lee' AND detail_ref=pg_temp.id(9218)
     FROM agent_audit WHERE id=pg_temp.id(9230)),
  'the answer and authority identify the authenticated respondent independently of the asker');
SELECT pg_temp.verify((SELECT reviewed_version=pg_temp.id(9506) AND effective_version=pg_temp.id(9519)
     AND requested_action_ref=effective_action_ref AND requested_revision=effective_revision
     AND requested_outcome='denied' AND action='closed'
     FROM agent_decision_records WHERE id=pg_temp.id(9522))
  AND (SELECT outcome='denied' AND reason_ref=pg_temp.id(9517)
    FROM agent_decisions WHERE id=pg_temp.id(9505)),
  'an authorized denial retains the reviewed and effective versions');
SELECT pg_temp.verify((SELECT array_agg(action ORDER BY position)=ARRAY['opened','refused','closed','refused']
     AND array_agg(position ORDER BY position)=ARRAY[1,2,3,4]::bigint[]
     FROM agent_decision_records WHERE decision_id=pg_temp.id(9405))
  AND (SELECT refusal='role_missing' FROM agent_decision_records WHERE id=pg_temp.id(9420))
  AND (SELECT refusal='closed' AND requested_outcome='denied'
    FROM agent_decision_records WHERE id=pg_temp.id(9422))
  AND (SELECT outcome='approved' AND answer_ref=pg_temp.id(9416) FROM agent_decisions WHERE id=pg_temp.id(9405))
  AND (SELECT count(*)=1 FROM agent_audit WHERE run_id=pg_temp.id(9400) AND event='decision.closed')
  AND (SELECT count(*)=2 FROM agent_audit WHERE run_id=pg_temp.id(9400) AND event='decision.refused'),
  'a revocation and a competing answer leave attributable refusals alongside the sole winner');
SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(event_id=pg_temp.id(9421) AND step_sequence=1
    AND visibility='public' AND payload_ref IS NULL AND provenance_ref=pg_temp.id(9405))
    FROM agent_feed_entries WHERE feed_id=pg_temp.id(9404) AND event='decision.closed')
  AND (SELECT count(*)=1 AND bool_and(trigger_id=pg_temp.id(9421) AND cause='decision.closed'
    AND root_run_id=pg_temp.id(9400)) FROM agent_ready_wakeups() WHERE target_id=pg_temp.id(9400)),
  'publish only the winning event and one wake-up for the exact originating run');
SELECT pg_temp.verify((SELECT cardinality(pending_timers)=0 AND cardinality(candidates)=1
    AND (snapshot).status='waiting' FROM agent_recovery_sources('red',pg_temp.id(9400)))
  AND (SELECT state='started' FROM agent_steps WHERE run_id=pg_temp.id(9400) AND sequence=1),
  'recovery sees the wake without prematurely consuming it or using obsolete timers');
SET LOCAL dream_agent.organization='blue';
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_decision_records WHERE decision_id=pg_temp.id(9405))
    AND NOT EXISTS(SELECT FROM agent_ready_wakeups() WHERE trigger_id=pg_temp.id(9421)),
    'the authorized answer stays in its original organization');
COMMIT;
RESET ROLE;
\echo Verified committed answer history, attribution, audit, safe feed and recovery on reconnect
