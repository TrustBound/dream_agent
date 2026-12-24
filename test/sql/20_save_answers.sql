SET ROLE fixture_writer;
SET dream_agent.organization='red';
BEGIN;
CREATE TEMPORARY TABLE answer_trees(n integer,kind text);
INSERT INTO answer_trees VALUES (9200,'question'),(9300,'approval'),(9400,'plan'),(9500,'approval');
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  SELECT 'red',pg_temp.id(n+1),'lee','per_source' FROM answer_trees;
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(n),owner,generation,lease_until
  FROM agent_run_trees CROSS JOIN answer_trees WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
  SELECT organization,pg_temp.id(n),pg_temp.id(n+1),agent_ref,agent_name,definition_version,
    pg_temp.id(n+2),pg_temp.id(n),0,agent_path,agent_refs,'running',started_by,started_by_roles,
    limits,mode,CASE WHEN n=9200 THEN 'manual' ELSE driver END FROM agent_runs CROSS JOIN answer_trees
    WHERE organization='red' AND id=pg_temp.id(8200);
INSERT INTO agent_feeds(organization,id,root_run_id) SELECT 'red',pg_temp.id(n+4),pg_temp.id(n) FROM answer_trees;
SELECT FROM answer_trees CROSS JOIN LATERAL agent_open_decision('red',pg_temp.id(n),pg_temp.id(401),2,
    pg_temp.id(n+2),pg_temp.id(n+3),
    ROW(pg_temp.id(n+5),pg_temp.id(n+6),answer_trees.kind,NULL,pg_temp.id(n+7),
        CASE WHEN n IN (9300,9500) THEN pg_temp.id(n+8) END,
        CASE WHEN n IN (9300,9500) THEN pg_temp.id(n+9) END,
        CASE WHEN n IN (9300,9500) THEN pg_temp.id(n+10) END,
        CASE WHEN n<>9300 THEN 'reviewer' END,CASE WHEN n=9300 THEN 'case' END,
        CASE WHEN n=9300 THEN 'v1' END,CASE WHEN n=9200 THEN 'lee' END,pg_temp.id(n+11)
    )::agent_decision_proposal,
    ARRAY[ROW(pg_temp.id(n+12),'remind',NULL,now())::agent_decision_timer],
    ROW(pg_temp.id(n+13),pg_temp.id(n+4),'creator',NULL)::agent_opening_event);
INSERT INTO agent_review_evidence(organization,id,decision_id,reviewed_version,
    review_policy_ref,review_policy_version,action_ref,revision)
  VALUES('red',pg_temp.id(9314),pg_temp.id(9305),pg_temp.id(9306),'case','v1',pg_temp.id(9308),pg_temp.id(9309));
COMMIT;

-- Trusted fixture for the application authority source. The authenticated
-- identity and current roles are resolved independently of the submission.
CREATE FUNCTION pg_temp.person(person text) RETURNS agent_respondent LANGUAGE sql AS $$
  SELECT ROW('red',person,NULL,ARRAY[pg_temp.id(91)])::agent_respondent
$$;
CREATE FUNCTION pg_temp.reply(n integer,choice text) RETURNS agent_reviewed_answer LANGUAGE sql AS $$
  SELECT ROW(pg_temp.id(n+5),pg_temp.id(n+6),
    CASE WHEN n IN (9300,9500) THEN pg_temp.id(n+8) END,
    CASE WHEN n IN (9300,9500) THEN pg_temp.id(n+9) END,choice,
    CASE WHEN choice='answered' THEN pg_temp.id(n+16) END,
    CASE WHEN choice='denied' THEN pg_temp.id(n+17) END)::agent_reviewed_answer
$$;
CREATE FUNCTION pg_temp.check_answer(n integer,choice text) RETURNS agent_answer_authority LANGUAGE sql AS $$
  SELECT ROW(pg_current_xact_id(),pg_temp.person('lee'),ARRAY['reviewer'],pg_temp.id(n+18),pg_temp.id(n+6),
    pg_temp.reply(n,choice),CASE WHEN n=9300 THEN 'case' END,CASE WHEN n=9300 THEN 'v1' END,
    CASE WHEN n=9300 THEN pg_temp.id(9314) END,CASE WHEN n=9300 THEN 'review_satisfied' END,
    'allow')::agent_answer_authority
$$;
CREATE FUNCTION pg_temp.save(n integer,record_key integer,basis agent_answer_authority)
RETURNS agent_decision_records LANGUAGE sql AS $$
  SELECT agent_save_answer((basis).respondent,(basis).request,basis,pg_temp.id(record_key),pg_temp.id(n+4))
$$;
BEGIN;
SELECT FROM agent_lock_decision('red',pg_temp.id(9205));
CREATE TEMPORARY TABLE outdated AS SELECT pg_temp.check_answer(9200,'answered') AS basis;
COMMIT;

BEGIN;
SELECT pg_temp.verify((pg_temp.save(9200,9220,basis)).refusal='authority_unavailable',
  'the result of an earlier transaction cannot authorize a response') FROM outdated;
DO $test$
DECLARE
  basis agent_answer_authority := pg_temp.check_answer(9200,'answered');
  different agent_reviewed_answer := basis.request;
BEGIN
  PERFORM pg_temp.verify((agent_save_answer(pg_temp.person('sam'),basis.request,basis,
    pg_temp.id(9221),pg_temp.id(9204))).refusal='authority_unavailable','a check cannot transfer to another actor');
  different.answer_ref := pg_temp.id(9250);
  PERFORM pg_temp.verify((agent_save_answer(basis.respondent,different,basis,
    pg_temp.id(9222),pg_temp.id(9204))).refusal='authority_unavailable','an altered answer needs its own check');
  basis.respondent := pg_temp.person('sam');
  PERFORM pg_temp.verify((pg_temp.save(9200,9223,basis)).refusal='not_assignee','the assignee still matters');
  basis.respondent := pg_temp.person('lee');
  basis.roles := ARRAY['former',NULL];
  PERFORM pg_temp.verify((pg_temp.save(9200,9224,basis)).refusal='role_missing','a missing current role refuses');
  basis.roles := ARRAY['reviewer'];
  basis.verdict := 'denied';
  PERFORM pg_temp.verify((pg_temp.save(9200,9225,basis)).refusal='authority_refused','a current denial wins');
  basis := pg_temp.check_answer(9200,'approved');
  PERFORM pg_temp.verify((pg_temp.save(9200,9226,basis)).refusal='invalid_answer','a question cannot grant approval');
  basis := pg_temp.check_answer(9200,'answered');
  basis.effective_version := pg_temp.id(9999);
  PERFORM pg_temp.verify((pg_temp.save(9200,9227,basis)).refusal='changed','the checked version must remain current');
  basis := pg_temp.check_answer(9200,'answered');
  basis.review_evidence_ref := pg_temp.id(9314);
  PERFORM pg_temp.verify((pg_temp.save(9200,9228,basis)).refusal='evidence_mismatch',
    'a role decision cannot consume policy evidence');
END
$test$;
SET LOCAL dream_agent.organization='blue';
SELECT pg_temp.reject($q$SELECT pg_temp.save(9200,9229,pg_temp.check_answer(9200,'answered'))$q$,'P0002');
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify((SELECT status='open' FROM agent_decisions WHERE id=pg_temp.id(9205))
    AND (SELECT count(*)=9 FROM agent_decision_records WHERE decision_id=pg_temp.id(9205) AND action='refused')
    AND (SELECT count(*)=9 FROM agent_audit WHERE run_id=pg_temp.id(9200) AND event='decision.refused')
    AND NOT EXISTS(SELECT FROM agent_wakeups WHERE target_id=pg_temp.id(9200)),
  'refusals preserve the pending question and its history without scheduling work');
SELECT pg_temp.reject($q$SELECT agent_save_answer(pg_temp.person('lee'),pg_temp.reply(9200,'answered'),
  pg_temp.check_answer(9200,'answered'),pg_temp.id(9229),pg_temp.id(9304))$q$,'23503');
SELECT pg_temp.verify((SELECT status='open' FROM agent_decisions WHERE id=pg_temp.id(9205))
    AND NOT EXISTS(SELECT FROM agent_audit WHERE id=pg_temp.id(9229)),
  'a mismatched feed rolls the closure and audit back');
COMMIT;

BEGIN;
SELECT FROM pg_temp.save(9200,9230,pg_temp.check_answer(9200,'answered'));
ROLLBACK;
BEGIN;
SELECT pg_temp.verify((SELECT status='open' FROM agent_decisions WHERE id=pg_temp.id(9205))
    AND NOT EXISTS(SELECT FROM agent_wakeups WHERE trigger_id=pg_temp.id(9230)),
  'an aborted answer cannot activate the run');
SELECT pg_temp.verify((pg_temp.save(9200,9230,pg_temp.check_answer(9200,'answered'))).action='closed',
  'the current assignee can answer');
SELECT pg_temp.verify((pg_temp.save(9200,9231,pg_temp.check_answer(9200,'answered'))).refusal='closed',
  'a second answer records a refusal and never closes twice');
COMMIT;

BEGIN;
DO $test$
DECLARE
  basis agent_answer_authority := pg_temp.check_answer(9300,'approved');
  changed agent_reviewed_answer := basis.request;
BEGIN
  changed.revision := pg_temp.id(9333);
  basis.request := changed;
  PERFORM pg_temp.verify((pg_temp.save(9300,9320,basis)).refusal='changed','reject a substituted action revision');
  basis := pg_temp.check_answer(9300,'approved');
  basis.policy_result := 'review_pending';
  PERFORM pg_temp.verify((pg_temp.save(9300,9321,basis)).refusal='review_unresolved','pending review stays open');
  basis.policy_result := 'review_denied';
  PERFORM pg_temp.verify((pg_temp.save(9300,9322,basis)).refusal='review_unresolved',
    'denial evidence cannot approve');
  basis := pg_temp.check_answer(9300,'approved');
  basis.review_evidence_ref := NULL;
  PERFORM pg_temp.verify((pg_temp.save(9300,9323,basis)).refusal='evidence_mismatch',
    'no evidence is no approval');
  basis.review_evidence_ref := pg_temp.id(9326);
  PERFORM pg_temp.verify((pg_temp.save(9300,9324,basis)).refusal='evidence_mismatch','unknown evidence refuses');
  basis := pg_temp.check_answer(9300,'approved');
  PERFORM pg_temp.verify((pg_temp.save(9300,9325,basis)).review_evidence_ref=pg_temp.id(9314),
    'record the verified evidence for the matching disposition');
END
$test$;
COMMIT;

BEGIN;
UPDATE agent_decisions SET version=pg_temp.id(9519),answered_by_role='manager'
  WHERE organization='red' AND id=pg_temp.id(9505);
DO $test$
DECLARE
  basis agent_answer_authority := pg_temp.check_answer(9500,'denied');
BEGIN
  basis.effective_version := pg_temp.id(9519);
  basis.verdict := 'allow_prior_view';
  PERFORM pg_temp.verify((pg_temp.save(9500,9520,basis)).refusal='role_missing',
    'prior screen permission cannot restore a revoked role');
  basis.roles := ARRAY['manager'];
  basis.verdict := 'allow';
  PERFORM pg_temp.verify((pg_temp.save(9500,9521,basis)).refusal='changed',
    'a check for only the current screen cannot authorize an earlier one');
  basis.verdict := 'allow_prior_view';
  PERFORM pg_temp.verify((pg_temp.save(9500,9522,basis)).action='closed',
    'current authority can explicitly accept a recorded version with unchanged action');
END
$test$;
COMMIT;
RESET dream_agent.organization;
RESET ROLE;
