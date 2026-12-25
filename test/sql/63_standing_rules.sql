SET ROLE fixture_migrator;
GRANT SELECT,INSERT ON agent_standing_rules,agent_rule_revocations TO fixture_writer;
GRANT SELECT,INSERT,UPDATE,DELETE ON agent_active_rules TO fixture_writer;
RESET ROLE;
SET ROLE fixture_writer;
SET dream_agent.organization='red';
BEGIN;
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  VALUES ('red',pg_temp.id(63101),'lee','shared');
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(63100),owner,generation,lease_until
  FROM agent_run_trees WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
  SELECT organization,pg_temp.id(63100),pg_temp.id(63101),agent_ref,agent_name,definition_version,
    pg_temp.id(63102),pg_temp.id(63100),0,agent_path,agent_refs,'running',started_by,started_by_roles,
    limits,mode,driver FROM agent_runs WHERE organization='red' AND id=pg_temp.id(8200);
INSERT INTO agent_feeds(organization,id,root_run_id) VALUES('red',pg_temp.id(63104),pg_temp.id(63100));
SELECT FROM agent_open_decision('red',pg_temp.id(63100),pg_temp.id(401),2,
  pg_temp.id(63102),pg_temp.id(63103),ROW(pg_temp.id(63105),pg_temp.id(63106),'approval',
  NULL,pg_temp.id(63107),pg_temp.id(63108),pg_temp.id(63109),pg_temp.id(63110),
  'reviewer',NULL,NULL,'lee',pg_temp.id(63111))::agent_decision_proposal,
  '{}', ROW(pg_temp.id(63114),pg_temp.id(63104),'creator',NULL)::agent_opening_event);
COMMIT;
BEGIN;
CREATE FUNCTION pg_temp.approve_rule(scope agent_rule_scope, checked_scope agent_rule_scope,
  reviewer text, grant_permission text, event_id integer) RETURNS agent_decision_records LANGUAGE plpgsql AS $$
DECLARE
  caller agent_respondent := ROW('red','lee',NULL,'{}');
  answer agent_reviewed_answer := ROW(pg_temp.id(63105),pg_temp.id(63106),pg_temp.id(63108),
    pg_temp.id(63109),'approved',NULL,NULL);
  basis agent_answer_authority := ROW(pg_current_xact_id(),caller,ARRAY[reviewer],pg_temp.id(63120),
    pg_temp.id(63106),answer,NULL,NULL,NULL,NULL,'allow');
  requested agent_rule_request := ROW(scope,pg_temp.id(63121),pg_temp.id(63122));
  checked agent_rule_request := ROW(checked_scope,pg_temp.id(63121),pg_temp.id(63122));
  proof agent_standing_authority := ROW(pg_current_xact_id(),basis,checked,pg_temp.id(63123),grant_permission);
BEGIN
  IF scope IS NULL THEN
    RETURN agent_save_answer(caller,answer,basis,pg_temp.id(event_id),pg_temp.id(63104));
  END IF;
  RETURN agent_save_standing_approval(caller,answer,basis,pg_temp.id(event_id),pg_temp.id(63104),requested,proof);
END
$$;
SELECT pg_temp.verify((pg_temp.approve_rule('organization','run','reviewer','allow',63130)).refusal='authority_refused',
  'a narrow grant cannot be widened by the request');
SELECT pg_temp.verify((pg_temp.approve_rule('run','run','reviewer','deny',63131)).refusal='authority_refused',
  'permission to answer is not authority to issue a grant');
SELECT pg_temp.verify((pg_temp.approve_rule('run','run','former','allow',63132)).refusal='role_missing',
  'current authority to answer remains mandatory');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_standing_rules)
  AND (SELECT status='open' FROM agent_decisions WHERE id=pg_temp.id(63105)),
  'denials leave the decision open and never issue a grant');
SAVEPOINT one_time;
SELECT pg_temp.verify((pg_temp.approve_rule(NULL,NULL,'reviewer',NULL,63133)).action='closed'
  AND NOT EXISTS(SELECT FROM agent_standing_rules),'one-time answer closes without a rule');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_active_rules),'one-time answer has no active grant');
ROLLBACK TO one_time;
SAVEPOINT broad;
SELECT FROM pg_temp.approve_rule('organization','organization','reviewer','allow',63134);
SELECT pg_temp.verify((agent_standing_candidate('red',pg_temp.id(63134),pg_temp.id(8200),
  pg_temp.id(63121))).granted_by='lee','organization grant can match a different run');
ROLLBACK TO broad;
SELECT FROM pg_temp.approve_rule('session','session','reviewer','allow',63135);
SELECT pg_temp.verify(agent_standing_candidate('red',pg_temp.id(63135),pg_temp.id(8200),
  pg_temp.id(63121)) IS NULL,'session grant cannot cross sessions');
ROLLBACK TO broad;
SELECT FROM pg_temp.approve_rule('run','run','reviewer','allow',63136);
SELECT pg_temp.verify((SELECT granted_by='lee' AND scope='run' AND pattern_ref=pg_temp.id(63122)
  AND authority_ref=pg_temp.id(63123) AND session_id=pg_temp.id(63101)
  FROM agent_standing_candidate('red',pg_temp.id(63136),pg_temp.id(63100),pg_temp.id(63121))),
  'rule binds actor, original scope, stable tool and reviewed argument pattern');
SELECT pg_temp.verify(agent_standing_candidate('red',pg_temp.id(63136),pg_temp.id(8200),pg_temp.id(63121)) IS NULL
  AND agent_standing_candidate('red',pg_temp.id(63136),pg_temp.id(63100),pg_temp.id(63124)) IS NULL,
  'a different run or tool cannot reuse the rule');
SELECT pg_temp.verify((pg_temp.approve_rule('run','run','reviewer','allow',63137)).refusal='closed',
  'repeating an answer never mints another rule');
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_standing_rules) AND NOT EXISTS(SELECT FROM agent_active_rules),
  'a different organization cannot see rules');
SELECT agent_use_organization('red');
CREATE FUNCTION pg_temp.withdraw_rule(permission text) RETURNS void LANGUAGE sql AS $$
  WITH who AS (SELECT ROW('red','lee',NULL,'{}')::agent_respondent AS caller)
  SELECT agent_revoke_rule(caller,pg_temp.id(63136),ROW(pg_current_xact_id(),caller,
    pg_temp.id(63136),pg_temp.id(63140),permission)::agent_rule_revocation_authority,pg_temp.id(63141)) FROM who
$$;
SELECT pg_temp.reject($q$SELECT pg_temp.withdraw_rule('deny')$q$,'42501');
SAVEPOINT withdrawal;
SELECT pg_temp.withdraw_rule('allow');
SELECT pg_temp.verify(agent_standing_candidate('red',pg_temp.id(63136),pg_temp.id(63100),pg_temp.id(63121)) IS NULL
  AND (SELECT count(*)=1 FROM agent_standing_rules)
  AND EXISTS(SELECT FROM agent_rule_revocations WHERE event_key=pg_temp.id(63141)),
  'revocation disables matching without removing grant history');
-- Retain the accepted grant for independent connection races.
ROLLBACK TO withdrawal;
COMMIT;
RESET ROLE;
RESET dream_agent.organization;
\echo Verified one-time and scoped approvals, current grant authority and revocation
