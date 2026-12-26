SET ROLE fixture_writer;
SET dream_agent.organization='red';
CREATE FUNCTION pg_temp.resolve_review(person text, event_key integer, choice integer)
RETURNS text LANGUAGE plpgsql AS $body$
DECLARE
  pending agent_decisions;
  principal agent_respondent;
  submitted agent_reviewed_answer;
  basis agent_answer_authority;
BEGIN
  pending := agent_lock_decision('red',pg_temp.id(95205));
  principal := ROW('red',person,NULL,ARRAY[]::uuid[])::agent_respondent;
  submitted := ROW(pending.id,pg_temp.id(95206),NULL,NULL,'answered',pg_temp.id(choice),NULL);
  -- The fixture supplies two currently eligible editors.
  basis := ROW(pg_current_xact_id(),principal,ARRAY['editor'],pg_temp.id(95213),pending.version,
    submitted,NULL,NULL,NULL,NULL,'allow');
  RETURN (agent_save_answer(principal,submitted,basis,pg_temp.id(event_key),pg_temp.id(95203))).action;
END
$body$;
