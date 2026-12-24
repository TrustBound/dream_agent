SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify((SELECT d.id=pg_temp.id(9120) AND d.status='open' AND d.version=pg_temp.id(9121)
  AND d.kind='approval' AND d.call_id='provider-call' AND d.review_policy_ref='review'
  AND d.review_policy_version='v2' AND d.answered_by_role IS NULL
  AND d.root_run_id=pg_temp.id(9100) AND d.asked_by=r.agent_path AND d.asked_by_refs=r.agent_refs
  AND r.status='waiting' AND r.run_version=pg_temp.id(9113) AND r.crash_count=0
  AND l.effective_version=d.version AND l.review_policy_ref=d.review_policy_ref
  AND l.review_policy_version=d.review_policy_version AND l.action='opened' AND l.position=1
  AND l.effective_action_ref=pg_temp.id(9123) AND l.effective_revision=pg_temp.id(9124)
  AND l.review_evidence_ref IS NULL AND l.reviewed_version IS NULL
  AND l.opened_step=s.sequence AND l.opened_session_id=s.session_id AND l.opened_run_id=s.run_id
  AND s.kind='decision' AND s.state='started' AND s.payload_ref=d.subject_ref AND s.call_id=d.call_id
  AND a.agent_refs=r.agent_refs AND a.target=d.id::text AND a.event='decision.opened'
  AND a.at=l.at AND l.at=s.started_at AND d.opened_at=s.started_at
  FROM agent_runs r JOIN agent_decisions d ON d.run_id=r.id
  JOIN agent_decision_records l ON l.decision_id=d.id
  JOIN agent_steps s ON s.run_id=r.id JOIN agent_audit a ON a.id=l.id AND a.run_id=r.id
  WHERE r.organization='red' AND r.id=pg_temp.id(9110)),
  'the opened decision records the exact path, action and policy without a fabricated approval');
SELECT pg_temp.verify((SELECT array_agg(action ORDER BY fire_at)=ARRAY['remind','escalate']
  AND bool_and(decision_id=pg_temp.id(9120) AND decision_version=pg_temp.id(9121)
    AND fired_at IS NULL AND outcome IS NULL)
  FROM agent_timers WHERE run_id=pg_temp.id(9110)),
  'all requested timers remain bound to the same open version');
SELECT pg_temp.verify((SELECT array_agg(run_id ORDER BY position)=ARRAY[pg_temp.id(9110),pg_temp.id(9100)]
  AND array_agg(position ORDER BY position)=ARRAY[1,2]::bigint[]
  AND array_agg(provenance_ref ORDER BY position)=ARRAY[pg_temp.id(9120),pg_temp.id(9140)]
  AND bool_and(step_sequence=1 AND visibility='public' AND event='decision.opened'
    AND root_run_id=pg_temp.id(9100) AND payload_ref IS NULL)
  FROM agent_feed_entries WHERE feed_id=pg_temp.id(9119)),
  'the feed orders both openings without exposing their private subjects');
SELECT pg_temp.verify((SELECT answered_by_role='editor' AND assigned_to='lee' AND action_ref IS NULL
  AND review_policy_ref IS NULL FROM agent_decisions WHERE id=pg_temp.id(9140))
  AND NOT EXISTS(SELECT FROM agent_timers WHERE decision_id=pg_temp.id(9140)),
  'role assignment and an empty schedule survive reconnect');
UPDATE agent_decisions SET assigned_to='sam',answered_by_role='lead',version=pg_temp.id(9145)
  WHERE id=pg_temp.id(9140);
SELECT pg_temp.verify((SELECT opened_role='editor' AND opened_assignee='lee'
  AND opened_timeline_ref=pg_temp.id(9143) AND effective_version=pg_temp.id(9141)
  FROM agent_decision_records WHERE decision_id=pg_temp.id(9140)),
  'a later reassignment leaves the opening facts intact');
SELECT pg_temp.reject('UPDATE agent_decision_records SET opened_role=NULL WHERE id=pg_temp.id(9144)','23514');
SET LOCAL dream_agent.organization='blue';
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_decision_records WHERE id=pg_temp.id(9129))
  AND NOT EXISTS(SELECT FROM agent_feed_entries WHERE feed_id=pg_temp.id(9119))
  AND NOT EXISTS(SELECT FROM agent_audit WHERE id=pg_temp.id(9129))
  AND NOT EXISTS(SELECT FROM agent_timers WHERE decision_id=pg_temp.id(9120)),
  'a second organization cannot read the decision opening');
ROLLBACK;
RESET ROLE;
\echo Verified committed decision, reviewer binding, source step, timers, audit and safe feed on reconnect
