SET ROLE fixture_writer;
SET dream_agent.organization='red';
BEGIN;
CREATE TEMPORARY TABLE scheduled(n integer,kind text);
INSERT INTO scheduled VALUES(9600,'approval'),(9700,'question'),(9800,'plan'),(9900,'question'),
  (101000,'approval'),(102000,'approval'),(103000,'approval');
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  SELECT 'red',pg_temp.id(n+1),'lee','shared' FROM scheduled;
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(n),owner,generation,lease_until
  FROM agent_run_trees CROSS JOIN scheduled WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
  SELECT organization,pg_temp.id(n),pg_temp.id(n+1),agent_ref,agent_name,definition_version,
    pg_temp.id(n+2),pg_temp.id(n),0,agent_path,agent_refs,'running',started_by,started_by_roles,
    limits,mode,driver FROM agent_runs CROSS JOIN scheduled WHERE organization='red' AND id=pg_temp.id(8200);
INSERT INTO agent_feeds(organization,id,root_run_id) SELECT 'red',pg_temp.id(n+4),pg_temp.id(n) FROM scheduled;

CREATE FUNCTION pg_temp.timer(n integer,action text,due timestamptz)
RETURNS agent_decision_timer LANGUAGE sql AS $$
  SELECT ROW(pg_temp.id(n),action,pg_temp.id(n+10),due)::agent_decision_timer
$$;
SELECT FROM scheduled CROSS JOIN LATERAL agent_open_decision('red',pg_temp.id(n),pg_temp.id(401),2,
    pg_temp.id(n+2),pg_temp.id(n+3),
    ROW(pg_temp.id(n+5),pg_temp.id(n+6),scheduled.kind,NULL,pg_temp.id(n+7),
        CASE WHEN scheduled.kind='approval' THEN pg_temp.id(n+8) END,CASE WHEN scheduled.kind='approval' THEN pg_temp.id(n+9) END,
        CASE WHEN scheduled.kind='approval' THEN pg_temp.id(n+10) END,'reviewer',NULL,NULL,'lee',pg_temp.id(n+11)
    )::agent_decision_proposal,
    CASE WHEN scheduled.kind='approval' THEN ARRAY[
      pg_temp.timer(n+20,'remind','2030-01-01 01:00+00'),
      pg_temp.timer(n+21,'escalate','2030-01-01 02:00+00'),
      pg_temp.timer(n+22,'deny','2030-01-01 03:00+00')]
    ELSE ARRAY[pg_temp.timer(n+20,CASE WHEN n=9700 THEN 'answer_default' ELSE 'deny' END,
      '2030-01-01 01:00+00')] END,
    ROW(pg_temp.id(n+13),pg_temp.id(n+4),'creator',NULL)::agent_opening_event);
COMMIT;

CREATE FUNCTION pg_temp.escalation(version_key integer,detail integer)
RETURNS agent_timer_escalation LANGUAGE sql AS $$
  SELECT ROW(pg_temp.id(detail),pg_temp.id(version_key),'manager','sam',
    ARRAY[pg_temp.timer(9640,'deny','2030-01-01 03:00+00')])::agent_timer_escalation
$$;

BEGIN;
SET LOCAL dream_agent.organization='blue';
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_pending_decision_timers('red'))
    AND agent_fire_decision_timer('red',pg_temp.id(9620),'2030-01-01 01:00+00',pg_temp.id(9660),NULL) IS NULL,
  'no other organization can recover or fire these timers');
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify(agent_fire_decision_timer('red',pg_temp.id(9620),'2030-01-01 00:59:59+00',
  pg_temp.id(9660),NULL) IS NULL,'an early delivery cannot fire the reminder');
SELECT pg_temp.reject($q$SELECT agent_fire_decision_timer('red',pg_temp.id(9620),'2030-01-01 01:00+00',
  pg_temp.id(9660),pg_temp.escalation(9607,9631))$q$,'22023');
UPDATE agent_timers SET action='answer_default' WHERE id=pg_temp.id(9620);
SELECT pg_temp.reject($q$SELECT agent_fire_decision_timer('red',pg_temp.id(9620),'2030-01-01 01:00+00',
  pg_temp.id(9660),NULL)$q$,'22023');
ROLLBACK;

BEGIN;
SELECT pg_temp.verify((agent_fire_decision_timer('red',pg_temp.id(9620),'2030-01-01 01:00+00',
  pg_temp.id(9660),NULL)).action='reminded','fire at the exact configured deadline');
ROLLBACK;
SELECT pg_temp.verify((SELECT fired_at IS NULL FROM agent_timers WHERE id=pg_temp.id(9620))
  AND NOT EXISTS(SELECT FROM agent_audit WHERE id=pg_temp.id(9660))
  AND NOT EXISTS(SELECT FROM agent_decision_records WHERE id=pg_temp.id(9660))
  AND NOT EXISTS(SELECT FROM agent_feed_entries WHERE event_id=pg_temp.id(9660)),
  'rollback preserves the pending timer and removes all traces of the firing');

BEGIN;
SELECT pg_temp.verify((agent_fire_decision_timer('red',pg_temp.id(9620),'2030-01-01 01:00+00',
  pg_temp.id(9660),NULL)).timer_id=pg_temp.id(9620),'record the reminder identity');
SELECT pg_temp.verify(agent_fire_decision_timer('red',pg_temp.id(9620),'2030-01-01 01:00+00',
  pg_temp.id(9670),NULL) IS NULL,'redelivery does not repeat a reminder');
SELECT pg_temp.reject($q$SELECT agent_fire_decision_timer('red',pg_temp.id(9621),'2030-01-01 02:00+00',
  pg_temp.id(9661),NULL)$q$,'22023');
SELECT pg_temp.reject($q$SELECT agent_fire_decision_timer('red',pg_temp.id(9621),'2030-01-01 02:00+00',
  pg_temp.id(9661),pg_temp.escalation(9606,9631))$q$,'22023');
SELECT pg_temp.reject($q$SELECT agent_fire_decision_timer('red',pg_temp.id(9621),'2030-01-01 02:00+00',
  pg_temp.id(9661),pg_temp.escalation(9651,9630))$q$,'22023');
SELECT pg_temp.verify((agent_fire_decision_timer('red',pg_temp.id(9621),'2030-01-01 02:00+00',
  pg_temp.id(9661),pg_temp.escalation(9651,9631))).action='escalated','advance the selected review version');
SELECT pg_temp.verify((SELECT status='open' AND version=pg_temp.id(9651) AND assigned_to='sam'
   AND answered_by_role='manager' AND revision=pg_temp.id(9609) FROM agent_decisions WHERE id=pg_temp.id(9605))
   AND NOT EXISTS(SELECT FROM agent_wakeups WHERE target_id=pg_temp.id(9600)),
  'neither notice nor escalation resolves a decision or wakes the waiting run');
COMMIT;
RESET dream_agent.organization;
RESET ROLE;
