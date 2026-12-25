-- The authority source belongs to the test application. Its role is locked
-- with the decision and never supplied by the reviewer.
CREATE FUNCTION pg_temp.check_escalation(person text,screen integer,revision_key integer,
  policy text,event_key integer) RETURNS agent_decision_records LANGUAGE plpgsql AS $body$
DECLARE
  caller agent_respondent := ROW('red',person,NULL,ARRAY[]::uuid[]);
  request agent_reviewed_answer := ROW(pg_temp.id(9605),pg_temp.id(screen),pg_temp.id(9608),
    pg_temp.id(revision_key),'approved',NULL,NULL);
  pending agent_decisions;
  current_roles text[];
  basis agent_answer_authority;
BEGIN
  pending := agent_lock_decision('red',request.decision_id);
  SELECT roles INTO current_roles FROM fixture_reviewers
    WHERE organization='red' AND reviewer=person FOR SHARE;
  basis := ROW(pg_current_xact_id(),caller,current_roles,pg_temp.id(74001),pending.version,
    request,NULL,NULL,NULL,NULL,policy);
  RETURN agent_save_answer(caller,request,basis,pg_temp.id(event_key),pg_temp.id(9604));
END
$body$;
