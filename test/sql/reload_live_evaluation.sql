BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT e.run_version=r.run_version AND e.agent_ref=r.agent_ref
  AND r.definition_version=e.definition_version AND r.run_version=pg_temp.id(32004)
  AND r.status='finished' AND r.outcome='{"status":"completed","output_ref":"protected"}'::jsonb
  AND e.judge_ref=pg_temp.id(32011) AND e.authority_ref=pg_temp.id(32012)
  AND e.budget_ref=pg_temp.id(32013) AND e.score_ref=pg_temp.id(32014)
  FROM agent_evaluations e JOIN agent_runs r ON r.id=e.run_id AND e.organization=r.organization
  WHERE e.id=pg_temp.id(32010)), 'judge evidence points to unchanged execution');
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_evaluations),'scores isolated');
COMMIT;
\echo Verified independent live scores, source version, authorization and budget references after reconnect
