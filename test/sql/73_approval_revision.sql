BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_content_bodies VALUES
  ('red',pg_temp.id(9310),'original'),
  ('red',pg_temp.id(75001),'edited amount'),
  ('red',pg_temp.id(75002),'hook rewrite'),
  ('red',pg_temp.id(75003),'changed tool version'),
  ('red',pg_temp.id(75004),'different destination');
INSERT INTO agent_action_revisions SELECT 'red',pg_temp.id(9308),pg_temp.id(n+10),pg_temp.id(n)
  FROM unnest(ARRAY[75001,75002,75003,75004]) n;
CREATE FUNCTION pg_temp.route_revision(revision_key integer,details_key integer,policy agent_revision_policy)
RETURNS agent_revision_route LANGUAGE sql AS $$
  SELECT agent_check_approval_revision('red',pg_temp.id(9305),pg_temp.id(9325),
    ROW('red',pg_temp.id(9308),pg_temp.id(revision_key),pg_temp.id(details_key))::agent_action_revisions,policy)
$$;
SELECT pg_temp.verify(pg_temp.route_revision(9309,9310,'fresh_review')='same_revision',
  'the exact original revision still needs live authority');
SELECT pg_temp.verify(pg_temp.route_revision(n+10,n,'fresh_review')='fresh_review'
  AND pg_temp.route_revision(n+10,n,'resubmit')='resubmit','no prior grant after any effective change')
  FROM unnest(ARRAY[75001,75002,75003,75004]) n;
SELECT pg_temp.reject($q$SELECT pg_temp.route_revision(9309,75002,'fresh_review')$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.route_revision(75011,75001,NULL)$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_check_approval_revision('red',pg_temp.id(9305),pg_temp.id(9320),
  ROW('red',pg_temp.id(9308),pg_temp.id(9309),pg_temp.id(9310))::agent_action_revisions,'resubmit')$q$,'55000');
-- An explicit reviewer edit requires its own answer on the new details.
INSERT INTO agent_decisions (organization,id,run_id,root_run_id,version,action_ref,revision,
  kind,asked_by,asked_by_refs,subject_ref,answered_by_role,timeline_ref,status)
  VALUES ('red',pg_temp.id(75020),pg_temp.id(9300),pg_temp.id(9300),pg_temp.id(75021),
    pg_temp.id(9308),pg_temp.id(75011),'approval','worker',ARRAY[pg_temp.id(69004)],
    pg_temp.id(75022),'reviewer',pg_temp.id(75023),'open');
DO $test$
DECLARE
  caller agent_respondent := ROW('red','lee',NULL,'{}');
  answer agent_reviewed_answer := ROW(pg_temp.id(75020),pg_temp.id(75021),pg_temp.id(9308),
    pg_temp.id(75011),'approved',NULL,NULL);
  basis agent_answer_authority := ROW(pg_current_xact_id(),caller,ARRAY['reviewer'],pg_temp.id(75024),
    pg_temp.id(75021),answer,NULL,NULL,NULL,NULL,'allow');
BEGIN
  PERFORM pg_temp.verify((agent_save_answer(caller,answer,basis,pg_temp.id(75025),pg_temp.id(9304))).action='closed',
    'record a new explicit answer for the edit');
END
$test$;
SELECT pg_temp.verify(agent_check_approval_revision('red',pg_temp.id(75020),pg_temp.id(75025),
  ROW('red',pg_temp.id(9308),pg_temp.id(75011),pg_temp.id(75001))::agent_action_revisions,'resubmit')='same_revision'
  AND pg_temp.route_revision(75011,75001,'resubmit')='resubmit','only the new receipt matches the reviewed edit');
DELETE FROM agent_content_bodies WHERE reference=pg_temp.id(9310);
SELECT pg_temp.reject($q$SELECT pg_temp.route_revision(9309,9310,'fresh_review')$q$,'55000');
SELECT pg_temp.verify((SELECT (fact).requested_outcome='approved' AND effective_details=pg_temp.id(9310)
  FROM agent_load_approval_history('red',pg_temp.id(9305)) WHERE (fact).id=pg_temp.id(9325)),
  'the replacement never mutates historical approval');
ROLLBACK;
