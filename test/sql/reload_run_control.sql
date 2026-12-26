BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT count(*)=4 FROM agent_runs WHERE root_run_id=pg_temp.id(30000)
  AND status='finished' AND outcome->>'status'='cancelled')
  AND (SELECT count(*)=4 FROM agent_steps WHERE kind='cancel' AND run_id IN
    (SELECT id FROM agent_runs WHERE root_run_id=pg_temp.id(30000)))
  AND (SELECT outcome='cancelled' FROM agent_decisions WHERE id=pg_temp.id(30070))
  AND (SELECT action='closed' FROM agent_decision_records WHERE decision_id=pg_temp.id(30070)),
  'waiting and active cancellations survive reconnect with decision history');
CREATE TEMP TABLE before_receipt ON COMMIT DROP AS SELECT pg_temp.execution_state(pg_temp.id(30010)) AS snapshot;
SELECT pg_temp.reject($q$INSERT INTO agent_tool_evidence VALUES('red',pg_temp.id(30010),pg_temp.id(30011),1,
  pg_temp.id(30061),pg_temp.id(30066),pg_temp.id(30065),pg_temp.id(30067),pg_temp.id(30060))$q$,'23503');
INSERT INTO agent_tool_evidence VALUES('red',pg_temp.id(30010),pg_temp.id(30011),1,
  pg_temp.id(30061),pg_temp.id(30062),pg_temp.id(30065),pg_temp.id(30067),pg_temp.id(30060));
SELECT pg_temp.verify((SELECT visibility='diagnostic' AND step_sequence=1 FROM agent_feed_entries
  WHERE event_id=pg_temp.id(30065)) AND (SELECT status='finished' FROM agent_runs WHERE id=pg_temp.id(30010)),
  'late evidence publishes without reactivation');
SELECT pg_temp.check_late(pg_temp.id(30010),snapshot,pg_temp.id(30065),pg_temp.id(30061)) FROM before_receipt;
\echo Verified run_control evidence without changing the run tree or wake queue
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_tool_evidence),'receipts isolated');
SELECT agent_use_organization('red');
CREATE FUNCTION pg_temp.restart(v integer,verdict text)
RETURNS agent_runs LANGUAGE sql AS $$
  WITH change AS (SELECT ROW('red',pg_temp.id(30000),pg_temp.id(v),'resume',pg_temp.id(30092))::agent_control_request AS request)
  SELECT agent_control_run(request,ROW(pg_current_xact_id(),
    ROW('red','lee',NULL,'{}')::agent_respondent,request,verdict,pg_temp.id(30091)),
    pg_temp.id(30080),2,pg_temp.id(30006),pg_temp.id(30007)) FROM change
$$;
SELECT pg_temp.reject($q$SELECT pg_temp.restart(30004,'deny')$q$,'42501');
SELECT pg_temp.reject($q$SELECT pg_temp.restart(30002,'allow')$q$,'55000');
SELECT pg_temp.verify((pg_temp.restart(30004,'allow')).status='ready','authorized explicit resume');
SELECT pg_temp.reject($q$SELECT pg_temp.restart(30004,'allow')$q$,'55000');
SELECT pg_temp.verify((SELECT count(*)=2 FROM agent_audit WHERE run_id=pg_temp.id(30000)
  AND event IN ('run.cancel','run.resume')),'preserve cancellation across resume');
SELECT pg_temp.verify((SELECT count(*)=2 FROM agent_run_controls WHERE run_id=pg_temp.id(30000)
  AND authority_ref=pg_temp.id(30091)), 'authority evidence survives resume');
SAVEPOINT check_old_worker;
SELECT FROM agent_control_run(
  ROW('red',pg_temp.id(30010),pg_temp.id(30014),'resume',pg_temp.id(30092)),
  ROW(pg_current_xact_id(),ROW('red','lee',NULL,'{}')::agent_respondent,
    ROW('red',pg_temp.id(30010),pg_temp.id(30014),'resume',pg_temp.id(30092))::agent_control_request,
    'allow',pg_temp.id(30091)),pg_temp.id(30080),2,pg_temp.id(30016),pg_temp.id(30017));
SELECT pg_temp.reject($q$SELECT FROM agent_finish_step('red',pg_temp.id(30010),pg_temp.id(30080),2,
  1,NULL,'{}','{}','{}','{}')$q$,'55000');
ROLLBACK TO check_old_worker;
COMMIT;
\echo Verified cancellation, late evidence and authorized resume after reconnect
