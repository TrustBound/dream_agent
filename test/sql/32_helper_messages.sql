SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version)=ARRAY[32],
  'helper message version');
SELECT pg_temp.verify(row_security_active('agent_helper_messages'),'messages are scoped on the owner');
GRANT SELECT,INSERT,UPDATE,DELETE,TRUNCATE ON agent_helper_messages TO fixture_writer;
RESET ROLE;
SET ROLE fixture_writer;

CREATE FUNCTION pg_temp.envelope(n integer)
RETURNS agent_scoped_message LANGUAGE sql AS $$
  SELECT ROW(pg_temp.id(n),pg_temp.id(n+1),pg_temp.id(21010),pg_temp.id(n+2))::agent_scoped_message
$$;
CREATE FUNCTION pg_temp.permission(n integer, permitted boolean)
RETURNS agent_message_grant LANGUAGE sql AS $$
  SELECT ROW(pg_current_xact_id(),permitted,pg_temp.id(21008),'red',pg_temp.id(21000),
    pg_temp.id(21011),pg_temp.id(72),'v2',pg_temp.envelope(n))::agent_message_grant
$$;
CREATE FUNCTION pg_temp.deliver(n integer,child integer,version integer)
RETURNS agent_helper_messages LANGUAGE sql AS $$
  SELECT agent_save_helper_message('red',pg_temp.id(21000),pg_temp.id(401),2,pg_temp.id(21002),
    pg_temp.envelope(n),pg_temp.permission(n,true),pg_temp.id(child),pg_temp.id(version),
    ROW(pg_temp.id(n+3),pg_temp.id(n+4),pg_temp.id(n+5))::agent_message_continuation)
$$;
BEGIN;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by,input_order) VALUES('red',pg_temp.id(21001),'lee','shared');
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(21000),pg_temp.id(401),2,lease_until FROM agent_run_trees
    WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(21000),pg_temp.id(21001),agent_ref,agent_name,definition_version,
    pg_temp.id(21002),pg_temp.id(21000),0,agent_path,agent_refs,'running',started_by,started_by_roles,
    limits,mode,driver FROM agent_runs WHERE organization='red' AND id=pg_temp.id(8200);
SELECT FROM agent_start_background_helper('red',pg_temp.id(21000),pg_temp.id(401),2,pg_temp.id(21002),
  ROW(pg_temp.id(21010),pg_temp.id(21011),pg_temp.id(21012),pg_temp.id(72),
      'research','v2','per_source',pg_temp.id(21013))::agent_helper_start,pg_temp.id(21020));
CREATE TEMP TABLE stale_grant AS SELECT pg_temp.permission(21100,true) AS old;
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT agent_finish_step('red',pg_temp.id(21000),pg_temp.id(401),2,1,NULL,'{}','{}','{}','{}');
SELECT agent_finish_step('red',pg_temp.id(21010),pg_temp.id(401),2,1,NULL,'{}','{}','{}','{}');
SELECT pg_temp.reject($q$SELECT agent_save_helper_message('red',pg_temp.id(21000),pg_temp.id(401),2,pg_temp.id(21002),
  pg_temp.envelope(21100),pg_temp.permission(21100,false),pg_temp.id(21010),pg_temp.id(21012),NULL)$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_save_helper_message('red',pg_temp.id(21000),pg_temp.id(401),2,pg_temp.id(21002),
  pg_temp.envelope(21100),(SELECT old FROM stale_grant),pg_temp.id(21010),pg_temp.id(21012),NULL)$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_save_helper_message('red',pg_temp.id(21000),pg_temp.id(401),2,pg_temp.id(21002),
  pg_temp.envelope(21100),pg_temp.permission(21110,true),pg_temp.id(21010),pg_temp.id(21012),NULL)$q$,'42501');
SELECT pg_temp.reject($q$SELECT agent_save_helper_message('red',pg_temp.id(21000),pg_temp.id(401),1,pg_temp.id(21002),
  pg_temp.envelope(21100),pg_temp.permission(21100,true),pg_temp.id(21010),pg_temp.id(21012),NULL)$q$,'55000');
SELECT pg_temp.reject('SELECT pg_temp.deliver(21100,99999,21012)','55000');
SELECT pg_temp.reject('SELECT pg_temp.deliver(21100,8310,8312)','55000');
SELECT pg_temp.reject('SELECT pg_temp.deliver(21100,21010,21002)','55000');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_helper_messages),'refusals leave no dispatch');
SELECT pg_temp.verify((pg_temp.deliver(21100,21010,21012)).child_id=pg_temp.id(21010),
  'address an active child without replacing it');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_wakeups WHERE trigger_id=pg_temp.id(21100)),
  'a partial input cannot wake the receiver');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((pg_temp.deliver(21100,21010,21012)).child_sequence=2,'recover the original input');
SELECT agent_finish_step('red',pg_temp.id(21000),pg_temp.id(401),2,2,NULL,'{}','{}','{}','{}');
SELECT agent_finish_step('red',pg_temp.id(21010),pg_temp.id(401),2,2,NULL,'{}','{}','{}','{}');
SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_wakeups WHERE trigger_id=pg_temp.id(21100)
  AND target_id=pg_temp.id(21010) AND cause='agent.message'),'one wake-up for the current child');
SELECT agent_start_step('red',pg_temp.id(21010),pg_temp.id(401),2,'run_finished',NULL,NULL,NULL,'{}');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT agent_finish_step('red',pg_temp.id(21010),pg_temp.id(401),2,3,pg_temp.id(21014),'{}','{}','{}','{}');
UPDATE agent_runs SET status='finished',run_version=pg_temp.id(21015),finished_at=clock_timestamp()
  WHERE id=pg_temp.id(21010);
SELECT pg_temp.verify((pg_temp.deliver(21110,21010,21015)).child_id=pg_temp.id(21113),
  'a finished child resumes on a new run');
SELECT pg_temp.verify((SELECT r.session_id=pg_temp.id(21011) AND s.input_order='per_source'
  AND r.root_run_id=pg_temp.id(21000) AND r.agent_ref=pg_temp.id(72) AND r.status='ready'
  FROM agent_runs r JOIN agent_sessions s ON r.session_id=s.id WHERE r.id=pg_temp.id(21113)),
  'keep the receiving session, ordering, binding and tree');
SELECT pg_temp.reject('SELECT pg_temp.deliver(21120,21010,21015)','55000');
SELECT pg_temp.verify((pg_temp.deliver(21120,21113,21114)).child_id=pg_temp.id(21113),
  'a later send to the original address reaches the same continuation');
COMMIT;
RESET ROLE;
