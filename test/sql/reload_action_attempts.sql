BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT count(*)=2 FROM agent_action_attempts a
  JOIN agent_content_removals m ON (m.organization,m.reference)=(a.organization,a.details_ref)
  JOIN agent_tool_dispatches d ON (d.organization,d.run_id,d.session_id,d.sequence,d.action_ref,d.revision)=(a.organization,a.run_id,a.session_id,a.sequence,a.action_ref,a.revision)
  WHERE a.action_ref=pg_temp.id(69040)), 'both attempts survive removal with their original dispatches');
SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(run_id=pg_temp.id(69000)
  AND action_ref=pg_temp.id(69040) AND revision=pg_temp.id(69052) AND details_ref=pg_temp.id(69032))
  FROM agent_action_attempts WHERE attempt_id=pg_temp.id(69070))
  AND NOT EXISTS(SELECT FROM agent_steps WHERE run_id=pg_temp.id(69010) AND call_id='contender'),
  'only the winning attempt retains the changed revision and dispatch step');
SELECT pg_temp.reject($q$DELETE FROM agent_action_attempts$q$,'23514');
COMMIT;
\echo Verified action identity across attempts and separate equal-value intents after reconnect
