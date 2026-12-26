-- The clock advances explicitly. Lock observation, not a sleep, orders the two sessions.
CREATE FUNCTION pg_temp.escalate() RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE
  n integer := current_setting('fixture.run')::integer;
  next_review agent_timer_escalation := ROW(pg_temp.id(n+31),pg_temp.id(n+51),'manager','sam',
    ARRAY[ROW(pg_temp.id(n+40),'deny',pg_temp.id(n+50),'2030-01-01 03:00+00')::agent_decision_timer]);
BEGIN
  RETURN (agent_fire_decision_timer('red',pg_temp.id(n+21),'2030-01-01 02:00+00',
    pg_temp.id(n+61),next_review)).action='escalated';
END
$$;

CREATE FUNCTION pg_temp.challenge(rival text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE
  n integer := current_setting('fixture.run')::integer;
  actor agent_respondent := ROW('red','lee',NULL,ARRAY[]::uuid[]);
  answer agent_reviewed_answer := ROW(pg_temp.id(n+5),pg_temp.id(n+6),pg_temp.id(n+8),
    pg_temp.id(n+9),'approved',NULL,NULL);
  change agent_reassignment := ROW(pg_temp.id(n+5),pg_temp.id(n+6),pg_temp.id(n+8),
    pg_temp.id(n+9),'alex',pg_temp.id(n+70));
  basis agent_reassignment_authority := ROW(pg_current_xact_id(),actor,change,pg_temp.id(n+71),
    pg_temp.id(n+6),'lee','reviewer',NULL,NULL,'allow');
  proof agent_answer_authority := ROW(pg_current_xact_id(),actor,ARRAY['reviewer'],pg_temp.id(n+72),
    pg_temp.id(n+6),answer,NULL,NULL,NULL,NULL,'allow');
BEGIN
  CASE rival
  WHEN 'timeout' THEN
    PERFORM pg_temp.verify(agent_fire_decision_timer('red',pg_temp.id(n+22),
      '2030-01-01 03:00+00',pg_temp.id(n+62),NULL) IS NULL,'old timer lost eligibility');
  WHEN 'reassign' THEN
    PERFORM pg_temp.verify((agent_reassign_decision(actor,change,basis,pg_temp.id(n+73),
      ARRAY[]::agent_decision_timer[],pg_temp.id(n+62))).refusal='changed','old assignment refused');
  WHEN 'answer' THEN
    PERFORM pg_temp.verify((agent_save_answer(actor,answer,proof,pg_temp.id(n+62),
      pg_temp.id(n+4))).refusal='changed','old authority cannot approve');
  END CASE;
  PERFORM pg_temp.verify(NOT EXISTS(SELECT FROM agent_wakeups WHERE target_id=pg_temp.id(n)),
    'stale request did not wake the worker');
  PERFORM pg_temp.verify((agent_fire_decision_timer('red',pg_temp.id(n+40),'2030-01-01 03:00+00',
    pg_temp.id(n+63),NULL)).requested_outcome='timed_out','only the replacement deadline closes');
  PERFORM pg_temp.verify((agent_save_answer(actor,answer,proof,pg_temp.id(n+64),
    pg_temp.id(n+4))).refusal='closed','duplicate answer refused after closure');
END
$$;

CREATE FUNCTION pg_temp.history() RETURNS void LANGUAGE plpgsql AS $$
DECLARE
  n integer := current_setting('fixture.run')::integer;
BEGIN
  PERFORM pg_temp.verify((SELECT count(*) FILTER(WHERE action='closed')=1
      AND count(*) FILTER(WHERE action='escalated')=1
      AND count(*) FILTER(WHERE refusal='closed')=1
      AND count(*) FILTER(WHERE refusal='changed')=CASE WHEN n=101000 THEN 0 ELSE 1 END
      AND bool_and(action<>'closed' OR requested_outcome='timed_out')
    FROM agent_decision_records WHERE decision_id=pg_temp.id(n+5))
    AND (SELECT count(*)=1 AND bool_and(trigger_id=pg_temp.id(n+63))
      FROM agent_wakeups WHERE target_id=pg_temp.id(n))
    AND (SELECT assigned_to='sam' AND outcome='timed_out' AND version=pg_temp.id(n+51)
      FROM agent_decisions WHERE id=pg_temp.id(n+5)),
    'history retained refusals and exactly one effective assignment, closure and wake');
END
$$;
