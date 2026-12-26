SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_mcp_tasks) AND NOT EXISTS(SELECT FROM agent_mcp_task_history),
  'another organization sees neither handles nor snapshots');
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(
    convert_from(b.body,'UTF8')='Task:Original/α' AND s.kind='tool_call' AND s.state='started'
    AND a.action_ref=pg_temp.id(94020) AND t.action='poll_task' AND t.detail_ref=h.observation_ref
    AND t.fire_at='2026-12-27 01:02:03.456+00' AND t.fired_at IS NULL)
  FROM agent_mcp_tasks m JOIN agent_action_attempts a USING(organization,attempt_id)
    JOIN agent_steps s USING(organization,run_id,session_id,sequence)
    JOIN agent_mcp_task_history h USING(organization,attempt_id)
    JOIN agent_content_bodies b ON (b.organization,b.reference)=(m.organization,m.handle_ref)
    JOIN agent_timers t ON t.id=h.timer_id WHERE a.run_id=pg_temp.id(94000)),
  'recover the original step, exact remote task ID and deadline after reconnect');
SELECT pg_temp.reject($q$SELECT agent_save_mcp_task(pg_temp.id(94000),pg_temp.id(403),3,pg_temp.id(94003),
  ROW('red',pg_temp.id(94022),pg_temp.id(94099),pg_temp.id(94024),pg_temp.id(94011)),
  ROW(pg_temp.id(94013),pg_temp.id(94012),'manual',NULL,NULL))$q$,'55000');
SELECT agent_save_mcp_task(pg_temp.id(94000),pg_temp.id(403),3,pg_temp.id(94003),
  ROW('red',pg_temp.id(94022),pg_temp.id(94023),pg_temp.id(94024),pg_temp.id(94011)),
  ROW(pg_temp.id(94013),pg_temp.id(94012),'manual',NULL,NULL));
SELECT pg_temp.reject($q$SELECT agent_save_mcp_task(pg_temp.id(94000),pg_temp.id(403),3,pg_temp.id(94003),
  ROW('red',pg_temp.id(94022),pg_temp.id(94023),pg_temp.id(94024),pg_temp.id(94011)),
  ROW(pg_temp.id(94012),NULL,'poll',pg_temp.id(94025),'2026-12-27 01:02:03.456+00'))$q$,'55000');
SELECT pg_temp.verify((SELECT outcome='superseded' FROM agent_timers WHERE id=pg_temp.id(94025)),
  'the earlier timer is no longer actionable');
SELECT pg_temp.reject($q$SELECT agent_save_mcp_task(pg_temp.id(94000),pg_temp.id(403),3,pg_temp.id(94003),
  ROW('red',pg_temp.id(94022),pg_temp.id(94023),pg_temp.id(94024),pg_temp.id(94011)),
  ROW(pg_temp.id(94014),pg_temp.id(94012),'finished',NULL,NULL))$q$,'23505');
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
WITH change AS (SELECT ROW('red',pg_temp.id(94000),pg_temp.id(94003),'cancel',pg_temp.id(94031))::agent_control_request AS request)
SELECT agent_control_run(request,ROW(pg_current_xact_id(),ROW('red','lee',NULL,'{}')::agent_respondent,
  request,'allow',pg_temp.id(94032)),pg_temp.id(403),3,pg_temp.id(94033),pg_temp.id(94034)) FROM change;
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
CREATE FUNCTION pg_temp.late_task(server integer, feed integer DEFAULT 94005) RETURNS agent_action_evidence LANGUAGE sql AS $$
  SELECT agent_save_late_mcp_task(
    ROW('red',pg_temp.id(94022),pg_temp.id(server),pg_temp.id(94024),pg_temp.id(94011)),
    ROW('red',pg_temp.id(server),pg_temp.id(94041),pg_temp.id(94042),pg_temp.id(94020),
      pg_temp.id(94021),pg_temp.id(94022),'2026-12-27 01:03:00+00',pg_temp.id(94014),pg_temp.id(94015)),
    pg_temp.id(feed))
$$;
CREATE TEMP TABLE before_receipt ON COMMIT DROP AS SELECT pg_temp.execution_state(pg_temp.id(94000)) AS snapshot;
SELECT pg_temp.reject('SELECT pg_temp.late_task(94099)','55000');
SELECT pg_temp.late_task(94023);
SELECT pg_temp.late_task(94023);
SELECT pg_temp.reject('SELECT pg_temp.late_task(94023,94099)','55000');
SELECT pg_temp.verify((SELECT status='finished' AND outcome->>'status'='cancelled'
    FROM agent_runs WHERE id=pg_temp.id(94000)) AND
  (SELECT count(*)=1 FROM agent_action_attempts WHERE run_id=pg_temp.id(94000)) AND
  (SELECT count(*)=1 FROM agent_action_evidence WHERE attempt_id=pg_temp.id(94022)) AND
  (SELECT count(*)=1 AND bool_and(visibility='diagnostic') FROM agent_feed_entries
    WHERE run_id=pg_temp.id(94000) AND event='tool.evidence'),
  'late success publishes evidence once without restarting or issuing another tool call');
SELECT pg_temp.check_late(pg_temp.id(94000),snapshot,pg_temp.id(94042),pg_temp.id(94020)) FROM before_receipt;
\echo Verified mcp_tasks evidence without changing the run tree or wake queue
COMMIT;
RESET ROLE;
\echo Verified task handle recovery, original timer, cancellation and one late result without restart
