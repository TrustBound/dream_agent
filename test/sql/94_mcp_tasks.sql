SET ROLE fixture_migrator;
SELECT pg_temp.verify(row_security_active('agent_mcp_tasks') AND row_security_active('agent_mcp_task_history'),
  'task handles and history enforce scope on the table owner');
GRANT SELECT,INSERT ON agent_mcp_tasks,agent_mcp_task_history TO fixture_writer;
RESET ROLE;
SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
INSERT INTO agent_content_bodies VALUES('red',pg_temp.id(94010),'arguments'),
  ('red',pg_temp.id(94011),'Task:Original/α'),('red',pg_temp.id(94012),'working'),
  ('red',pg_temp.id(94013),'still working'),('red',pg_temp.id(94014),'completed'),
  ('red',pg_temp.id(94015),'remote receipt');
INSERT INTO agent_action_revisions VALUES('red',pg_temp.id(94020),pg_temp.id(94021),pg_temp.id(94010));
INSERT INTO agent_sessions(organization,id,created_by) VALUES('red',pg_temp.id(94001),'lee');
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(94000),pg_temp.id(401),2,lease_until FROM agent_run_trees
    WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
  run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(94000),pg_temp.id(94001),agent_ref,agent_name,'tool-v1',
    pg_temp.id(94002),pg_temp.id(94000),0,agent_path,agent_refs,'running',started_by,started_by_roles,
    limits,mode,driver FROM agent_runs WHERE organization='red' AND id=pg_temp.id(8200);
INSERT INTO agent_feeds(organization,id,root_run_id) VALUES('red',pg_temp.id(94005),pg_temp.id(94000));
SELECT agent_start_action_attempt('red',pg_temp.id(94000),pg_temp.id(401),2,pg_temp.id(94002),
  pg_temp.id(94020),pg_temp.id(94021),pg_temp.id(94010),pg_temp.id(94022),'transport-only');
COMMIT;

CREATE FUNCTION pg_temp.task_binding() RETURNS agent_mcp_tasks LANGUAGE sql AS $$
  SELECT ROW('red',pg_temp.id(94022),pg_temp.id(94023),pg_temp.id(94024),pg_temp.id(94011))::agent_mcp_tasks
$$;
CREATE FUNCTION pg_temp.bind_task(version_key integer DEFAULT 94002) RETURNS agent_mcp_task_history LANGUAGE sql AS $$
  SELECT agent_save_mcp_task(pg_temp.id(94000),pg_temp.id(401),2,pg_temp.id(version_key),pg_temp.task_binding(),
    ROW(pg_temp.id(94012),NULL,'poll',pg_temp.id(94025),'2026-12-27 01:02:03.456+00'))
$$;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.bind_task();
ROLLBACK;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_mcp_tasks) AND
  NOT EXISTS(SELECT FROM agent_timers WHERE id=pg_temp.id(94025)) AND
  (SELECT count(*)=1 FROM agent_action_attempts WHERE run_id=pg_temp.id(94000)),
  'an uncertain dispatch stays on the original attempt without a poll timer');
SELECT pg_temp.reject($q$SELECT agent_save_mcp_task(pg_temp.id(94000),pg_temp.id(401),2,
  pg_temp.id(94002),pg_temp.task_binding(),ROW(pg_temp.id(94012),NULL,'poll',NULL,NULL))$q$,'22023');
SELECT pg_temp.reject($q$SELECT agent_save_mcp_task(pg_temp.id(94000),pg_temp.id(401),2,
  pg_temp.id(94002),pg_temp.task_binding(),ROW(pg_temp.id(94012),pg_temp.id(94014),'manual',NULL,NULL))$q$,'55000');
SELECT pg_temp.bind_task();
UPDATE agent_runs SET status='waiting',run_version=pg_temp.id(94003) WHERE id=pg_temp.id(94000);
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
SAVEPOINT missing_handle;
DELETE FROM agent_content_bodies WHERE organization='red' AND reference=pg_temp.id(94011);
SELECT pg_temp.reject('SELECT pg_temp.bind_task(94003)','55000');
SELECT pg_temp.verify(EXISTS(SELECT FROM agent_mcp_tasks WHERE attempt_id=pg_temp.id(94022)),
  'removing a private handle preserves the original dispatch binding');
ROLLBACK TO missing_handle;
SAVEPOINT missing_snapshot;
DELETE FROM agent_content_bodies WHERE organization='red' AND reference=pg_temp.id(94012);
SELECT pg_temp.reject('SELECT pg_temp.bind_task(94003)','55000');
SELECT pg_temp.verify(EXISTS(SELECT FROM agent_mcp_task_history WHERE observation_ref=pg_temp.id(94012)),
  'deleted evidence cannot restore the task from metadata alone');
ROLLBACK TO missing_snapshot;
SELECT pg_temp.bind_task(94003);
SELECT pg_temp.reject($q$SELECT agent_save_mcp_task(pg_temp.id(94000),pg_temp.id(401),2,
  pg_temp.id(94003),pg_temp.task_binding(),ROW(pg_temp.id(94012),NULL,'poll',pg_temp.id(94025),
    '2026-12-28 01:02:03.456+00'))$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_save_mcp_task(pg_temp.id(94000),pg_temp.id(401),2,
  pg_temp.id(94003),pg_temp.task_binding(),ROW(pg_temp.id(94013),pg_temp.id(94012),'manual',
    pg_temp.id(94026),'2026-12-28 01:02:03.456+00'))$q$,'22023');
SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_timers WHERE run_id=pg_temp.id(94000)),
  'lost acknowledgement preserves the exact poll deadline');
UPDATE agent_run_trees SET owner=pg_temp.id(403),generation=3 WHERE root_run_id=pg_temp.id(94000);
SELECT pg_temp.reject('SELECT pg_temp.bind_task(94003)','55000');
COMMIT;
RESET ROLE;
