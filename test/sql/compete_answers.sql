SET ROLE fixture_writer;
SET dream_agent.organization='red';

-- A trusted application adapter first locks the decision, then resolves
-- current reviewer membership using the same transaction.
CREATE FUNCTION pg_temp.respond(event_key integer,disposition text) RETURNS text
LANGUAGE plpgsql AS $body$
DECLARE
  pending agent_decisions;
  principal agent_respondent;
  submitted agent_reviewed_answer;
  basis agent_answer_authority;
  membership text[];
BEGIN
  pending := agent_lock_decision('red',pg_temp.id(9405));
  SELECT roles INTO STRICT membership FROM fixture_reviewers
    WHERE organization='red' AND person='lee' FOR SHARE;
  principal := ROW('red','lee',NULL,ARRAY[]::uuid[])::agent_respondent;
  submitted := ROW(pg_temp.id(9405),pg_temp.id(9406),NULL,NULL,disposition,
    CASE WHEN disposition='approved' THEN pg_temp.id(9416) END,
    CASE WHEN disposition='denied' THEN pg_temp.id(9417) END)::agent_reviewed_answer;
  basis := ROW(pg_current_xact_id(),principal,membership,pg_temp.id(9418),pending.version,
    submitted,NULL,NULL,NULL,NULL,'allow')::agent_answer_authority;
  RETURN (agent_save_answer(principal,submitted,basis,pg_temp.id(event_key),pg_temp.id(9404))).action;
END
$body$;
