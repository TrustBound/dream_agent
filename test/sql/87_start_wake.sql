BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by) VALUES('red',pg_temp.id(88000),'lee');
INSERT INTO agent_run_trees(organization,root_run_id,generation) VALUES('red',pg_temp.id(88001),0);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
  run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
VALUES('red',pg_temp.id(88001),pg_temp.id(88000),pg_temp.id(88002),'manual','v1',
  pg_temp.id(88003),pg_temp.id(88001),0,'manual',ARRAY[pg_temp.id(88002)],'ready','lee',ARRAY['member'],
  '{}','explicit','manual');
SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_ready_wakeups() w
  JOIN agent_runs r ON r.organization=w.organization AND r.id=w.target_id
  WHERE w.trigger_id=pg_temp.id(88003) AND w.cause='run_start' AND r.driver='manual'
    AND r.status='ready' AND w.accepted_transaction=pg_current_xact_id()),
  'manual availability preserves its driver');
ROLLBACK;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_ready_wakeups()
  WHERE trigger_id=pg_temp.id(88003)), 'rollback removes start work');
ROLLBACK;
