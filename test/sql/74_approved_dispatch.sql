GRANT SELECT,INSERT,UPDATE,DELETE ON agent_dispatch_approvals TO fixture_writer;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
-- An application-owned integration. The approved precondition names
-- the business version, not the worker generation.
CREATE TEMP TABLE destination(id uuid PRIMARY KEY, version uuid, applied uuid);
INSERT INTO destination VALUES(pg_temp.id(76000),pg_temp.id(76001),NULL);
CREATE TEMP TABLE authority(person text PRIMARY KEY, permitted boolean);
INSERT INTO authority VALUES('lee',true);
INSERT INTO agent_content_bodies VALUES('red',pg_temp.id(76002),'approved account, amount, version and destination'),
  ('red',pg_temp.id(76003),'edited account');
INSERT INTO agent_action_revisions VALUES('red',pg_temp.id(76004),pg_temp.id(76005),pg_temp.id(76002)),
  ('red',pg_temp.id(76004),pg_temp.id(76006),pg_temp.id(76003));
INSERT INTO agent_feeds VALUES('red',pg_temp.id(76007),pg_temp.id(69010));
INSERT INTO agent_decisions (organization,id,run_id,root_run_id,version,action_ref,revision,
  kind,asked_by,asked_by_refs,subject_ref,answered_by_role,timeline_ref,status)
  VALUES ('red',pg_temp.id(76008),pg_temp.id(69010),pg_temp.id(69010),pg_temp.id(76009),
    pg_temp.id(76004),pg_temp.id(76005),'approval','worker',ARRAY[pg_temp.id(69004)],
    pg_temp.id(76010),'reviewer',pg_temp.id(76011),'open');
DO $test$
DECLARE
  caller agent_respondent := ROW('red','lee',NULL,'{}');
  answer agent_reviewed_answer := ROW(pg_temp.id(76008),pg_temp.id(76009),pg_temp.id(76004),
    pg_temp.id(76005),'approved',NULL,NULL);
  basis agent_answer_authority := ROW(pg_current_xact_id(),caller,ARRAY['reviewer'],pg_temp.id(76012),
    pg_temp.id(76009),answer,NULL,NULL,NULL,NULL,'allow');
BEGIN
  PERFORM pg_temp.verify((agent_save_answer(caller,answer,basis,pg_temp.id(76013),pg_temp.id(76007))).action='closed',
    'approval committed before revocation');
END
$test$;
CREATE FUNCTION pg_temp.propose(revision_id integer, details_id integer)
RETURNS agent_approved_dispatch LANGUAGE sql AS $$
  SELECT ROW('red',pg_temp.id(69010),pg_temp.id(69013),1,pg_temp.id(69012),
    pg_temp.id(76008),pg_temp.id(76013),ROW('red',pg_temp.id(76004),pg_temp.id(revision_id),
      pg_temp.id(details_id))::agent_action_revisions,'fresh_review',pg_temp.id(76014),'rpc')::agent_approved_dispatch
$$;
CREATE FUNCTION pg_temp.permission(request agent_approved_dispatch)
RETURNS agent_dispatch_authority LANGUAGE sql AS $$
  SELECT ROW(pg_current_xact_id(),request,pg_temp.id(76015),permitted)::agent_dispatch_authority
    FROM authority WHERE person='lee' FOR SHARE
$$;
CREATE TEMP TABLE old_authority AS SELECT pg_temp.permission(pg_temp.propose(76005,76002)) AS snapshot;
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
UPDATE authority SET permitted=false;
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT agent_start_approved_attempt(pg_temp.propose(76005,76002),
  snapshot) FROM old_authority$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_start_approved_attempt(pg_temp.propose(76005,76002),
  pg_temp.permission(pg_temp.propose(76005,76002)))$q$,'55000');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_tool_dispatches WHERE action_ref=pg_temp.id(76004))
  AND NOT EXISTS(SELECT FROM agent_steps WHERE payload_ref=pg_temp.id(76002)),
  'revoked after approval means no committed dispatch');
UPDATE authority SET permitted=true;
SELECT pg_temp.reject($q$SELECT agent_start_approved_attempt(pg_temp.propose(76006,76003),
  pg_temp.permission(pg_temp.propose(76005,76002)))$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_start_approved_attempt(pg_temp.propose(76006,76003),
  pg_temp.permission(pg_temp.propose(76006,76003)))$q$,'55000');
SELECT agent_start_approved_attempt(pg_temp.propose(76005,76002),
  pg_temp.permission(pg_temp.propose(76005,76002)));
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT r.id=pg_temp.id(76013) AND a.authority_ref=pg_temp.id(76015)
  FROM agent_dispatch_approvals a JOIN agent_decision_records r USING(organization,decision_id,position)
  WHERE a.attempt_id=pg_temp.id(76014)), 'the admitted attempt retains the original decision and current authority');
SELECT pg_temp.reject($q$DELETE FROM agent_dispatch_approvals$q$,'23514');
UPDATE destination SET version=pg_temp.id(76016);
WITH writes AS (
 UPDATE destination SET applied=pg_temp.id(76004)
 WHERE id=pg_temp.id(76000) AND version=pg_temp.id(76001) RETURNING *
)
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM writes) AND EXISTS(SELECT FROM agent_action_attempts
 WHERE attempt_id=pg_temp.id(76014)),'changed business state rejects an authorized dispatch at application time');
SELECT pg_temp.verify((SELECT applied IS NULL FROM destination),'no stale destination write');
COMMIT;
