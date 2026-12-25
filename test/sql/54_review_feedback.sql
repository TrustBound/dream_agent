SET ROLE fixture_migrator;
SELECT pg_temp.verify(row_security_active('agent_review_feedback'),'feedback receipts scoped on owner');
GRANT SELECT,INSERT,UPDATE,DELETE,TRUNCATE ON agent_review_feedback TO fixture_writer;
RESET ROLE;
SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by,input_order) VALUES('red',pg_temp.id(44001),'lee','shared');
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(44000),pg_temp.id(401),2,lease_until FROM agent_run_trees
    WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(44000),pg_temp.id(44001),agent_ref,agent_name,'summary-v1',
    pg_temp.id(44002),pg_temp.id(44000),0,agent_path,agent_refs,'running',started_by,started_by_roles,
    limits,mode,driver FROM agent_runs WHERE organization='red' AND id=pg_temp.id(8200);
SELECT FROM agent_start_step('red',pg_temp.id(44000),pg_temp.id(401),2,'workflow_step',NULL,
  '[["1"]]',pg_temp.id(44003),'{}');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_start_workflow_child('red',pg_temp.id(44000),pg_temp.id(401),2,
  pg_temp.id(44002),'[["1"]]','[["1"],null]',ROW(pg_temp.id(44100),pg_temp.id(44101),
    pg_temp.id(44102),pg_temp.id(72),'count','measure-v1','shared',pg_temp.id(44103))::agent_helper_start);
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_finish_step('red',pg_temp.id(44000),pg_temp.id(401),2,3,NULL,'{}','{}','{}','{}');
SELECT FROM agent_finish_step('red',pg_temp.id(44100),pg_temp.id(401),2,1,NULL,'{}','{}','{}','{}');
SELECT FROM agent_start_step('red',pg_temp.id(44100),pg_temp.id(401),2,'run_finished',NULL,NULL,NULL,'{}');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_finish_step('red',pg_temp.id(44100),pg_temp.id(401),2,2,pg_temp.id(44104),'{}','{}','{}','{}');
UPDATE agent_runs SET status='finished',run_version=pg_temp.id(44105),finished_at=now()
  WHERE organization='red' AND id=pg_temp.id(44100);
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_finish_workflow_child('red',pg_temp.id(44000),pg_temp.id(401),2,
  pg_temp.id(44002),'[["1"]]','[["1"],null]',pg_temp.id(44100),pg_temp.id(44105),2,'{}','{}','{}');
SELECT FROM agent_finish_step('red',pg_temp.id(44000),pg_temp.id(401),2,1,pg_temp.id(44104),'{}','{}','{}','{}');
SELECT FROM agent_start_step('red',pg_temp.id(44000),pg_temp.id(401),2,'workflow_step',NULL,
  '["review/round-1"]',pg_temp.id(44004),'{}');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_start_workflow_child('red',pg_temp.id(44000),pg_temp.id(401),2,
  pg_temp.id(44002),'["review/round-1"]','["review/round-1",null]',ROW(pg_temp.id(44200),pg_temp.id(44201),
    pg_temp.id(44202),pg_temp.id(73),'describe','describe-v1','shared',pg_temp.id(44104))::agent_helper_start);
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_finish_step('red',pg_temp.id(44000),pg_temp.id(401),2,6,NULL,'{}','{}','{}','{}');
SELECT FROM agent_finish_step('red',pg_temp.id(44200),pg_temp.id(401),2,1,NULL,'{}','{}','{}','{}');
SELECT FROM agent_start_step('red',pg_temp.id(44200),pg_temp.id(401),2,'run_finished',NULL,NULL,NULL,'{}');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_finish_step('red',pg_temp.id(44200),pg_temp.id(401),2,2,pg_temp.id(44204),'{}','{}','{}','{}');
UPDATE agent_runs SET status='finished',run_version=pg_temp.id(44205),finished_at=now()
  WHERE organization='red' AND id=pg_temp.id(44200);
COMMIT;

CREATE FUNCTION pg_temp.review_target(session_key integer, verdict integer, source_key integer)
RETURNS agent_review_target LANGUAGE sql AS $$
  SELECT ROW('red',pg_temp.id(44000),pg_temp.id(44100),pg_temp.id(session_key),
    pg_temp.id(72),'measure-v1',pg_temp.id(44104),pg_temp.id(44200),
    '["review/round-1"]',pg_temp.id(verdict),pg_temp.id(source_key))::agent_review_target
$$;
CREATE FUNCTION pg_temp.feedback(t agent_review_target, permitted boolean, generation bigint)
RETURNS agent_review_feedback LANGUAGE sql AS $$
  SELECT agent_accept_review_feedback(t,pg_temp.id(401),generation,pg_temp.id(44002),
    ROW(pg_current_xact_id(),permitted,pg_temp.id(44300),t)::agent_review_grant)
$$;

BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject('SELECT pg_temp.feedback(pg_temp.review_target(44101,44204,44301),true,2)','55000');
SELECT FROM agent_finish_workflow_child('red',pg_temp.id(44000),pg_temp.id(401),2,
  pg_temp.id(44002),'["review/round-1"]','["review/round-1",null]',pg_temp.id(44200),pg_temp.id(44205),2,'{}','{}','{}');
SELECT FROM agent_accept_input('red',pg_temp.id(44101),pg_temp.id(44303),pg_temp.id(44304));
CREATE TEMP TABLE prior_review AS SELECT ROW(pg_current_xact_id(),true,pg_temp.id(44300),
  pg_temp.review_target(44101,44204,44301))::agent_review_grant AS basis;
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT agent_accept_review_feedback(pg_temp.review_target(44101,44204,44301),
  pg_temp.id(401),2,pg_temp.id(44002),(SELECT basis FROM prior_review))$q$,'42501');
SELECT pg_temp.reject('SELECT pg_temp.feedback(pg_temp.review_target(44101,44204,44301),false,2)','42501');
SELECT pg_temp.reject('SELECT pg_temp.feedback(pg_temp.review_target(44101,44204,44301),true,1)','55000');
SELECT pg_temp.reject('SELECT pg_temp.feedback(pg_temp.review_target(44201,44204,44301),true,2)','55000');
SELECT pg_temp.reject('SELECT pg_temp.feedback(pg_temp.review_target(44101,44104,44301),true,2)','55000');
SELECT FROM agent_accept_input('red',pg_temp.id(44101),pg_temp.id(44301),pg_temp.id(44200));
SELECT pg_temp.reject('SELECT pg_temp.feedback(pg_temp.review_target(44101,44204,44301),true,2)','23505');
ROLLBACK;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM pg_temp.feedback(pg_temp.review_target(44101,44204,44301),true,2);
ROLLBACK;

BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_review_feedback) AND
  (SELECT count(*)=1 FROM agent_session_inputs WHERE session_id=pg_temp.id(44101)),
  'aborted feedback leaves neither receipt nor new position');
SELECT pg_temp.verify((pg_temp.feedback(pg_temp.review_target(44101,44204,44301),true,2)).accepted_position=2,
  'feedback follows the earlier session input');
SELECT pg_temp.reject('SELECT pg_temp.feedback(pg_temp.review_target(44101,44204,44301),false,2)','42501');
SELECT pg_temp.reject('SELECT pg_temp.feedback(pg_temp.review_target(44101,44204,44302),true,2)','55000');
SELECT pg_temp.reject('DELETE FROM agent_review_feedback','23514');
ROLLBACK;
RESET ROLE;
