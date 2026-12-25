BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by)
  SELECT 'red',pg_temp.id(n+1),'lee' FROM unnest(ARRAY[39000,39010]) n;
INSERT INTO agent_run_trees(organization,root_run_id,generation) VALUES ('red',pg_temp.id(39000),0);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,parent_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver)
  SELECT organization,pg_temp.id(n),pg_temp.id(n+1),pg_temp.id(n+3),'worker','v1',
    pg_temp.id(n+2),pg_temp.id(39000),CASE WHEN n<>39000 THEN pg_temp.id(39000) END,depth,agent_path,
    CASE WHEN n=39000 THEN ARRAY[pg_temp.id(39003)] ELSE ARRAY[pg_temp.id(39003),pg_temp.id(n+3)] END,
    CASE WHEN n=39000 THEN 'waiting' ELSE 'running' END,started_by,started_by_roles,limits,mode,'automatic'
    FROM agent_runs CROSS JOIN unnest(ARRAY[39000,39010]) n
    WHERE organization='red' AND id=pg_temp.id(CASE WHEN n=39000 THEN 8200 ELSE 8210 END);
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT agent_claim_tree('red',pg_temp.id(39000),pg_temp.id(39080),9007199254740993);
SELECT agent_register_process('red',pg_temp.id(n),pg_temp.id(39080),1,pg_temp.id(n+2),pg_temp.id(n+5),3)
  FROM unnest(ARRAY[39000,39010]) n;
SELECT pg_temp.reject($q$SELECT agent_park_process('red',pg_temp.id(39010),pg_temp.id(39080),1,
  pg_temp.id(39012),pg_temp.id(39015))$q$,'55000');
SELECT pg_temp.verify(NOT agent_park_process('red',pg_temp.id(39000),pg_temp.id(39080),1,
  pg_temp.id(39002),pg_temp.id(39005)), 'a parked lead retains ownership for its running child');
SELECT pg_temp.verify((agent_renew_tree('red',pg_temp.id(39000),pg_temp.id(39080),1,9007199254740993)).generation=1,
  'the shared claim renews after the lead exits');
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
UPDATE agent_runs SET status='waiting',run_version=pg_temp.id(39016) WHERE id=pg_temp.id(39010);
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify(NOT agent_park_process('red',pg_temp.id(39000),pg_temp.id(39080),1,
  pg_temp.id(39002),pg_temp.id(39005)), 'a warm waiting helper still owns its process');
SELECT pg_temp.verify((agent_renew_tree('red',pg_temp.id(39000),pg_temp.id(39080),1,9007199254740993)).generation=1,
  'the hibernating child keeps the original generation renewable after its lead parks');
SELECT pg_temp.reject($q$SELECT agent_park_process('red',pg_temp.id(39010),pg_temp.id(39080),1,
  pg_temp.id(39012),pg_temp.id(39015))$q$,'55000');
SELECT pg_temp.verify(agent_park_process('red',pg_temp.id(39010),pg_temp.id(39080),1,
  pg_temp.id(39016),pg_temp.id(39015)), 'the last exit releases the tree');
SELECT pg_temp.reject($q$SELECT agent_renew_tree('red',pg_temp.id(39000),pg_temp.id(39080),1,1)$q$,'55000');
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
CREATE FUNCTION pg_temp.wake_parked() RETURNS agent_wakeups LANGUAGE sql AS $$
  SELECT agent_claim_parked_work('red',pg_temp.id(39000),pg_temp.id(39081),9007199254740993,
    pg_temp.id(39090),pg_temp.id(39010),pg_temp.id(39016))
$$;
SELECT pg_temp.reject('SELECT pg_temp.wake_parked()','55000');
SELECT agent_enqueue_wakeup('red',ROW(pg_temp.id(39090),pg_temp.id(39010),'resume'),pg_temp.id(39000),now());
SELECT pg_temp.reject('SELECT pg_temp.wake_parked()','55000');
SELECT pg_temp.verify((SELECT owner IS NULL AND generation=1 FROM agent_run_trees
  WHERE root_run_id=pg_temp.id(39000)), 'uncommitted work cannot revive the tree');
COMMIT;
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify((pg_temp.wake_parked()).claimed_generation=2,'claim the committed trigger with new ownership');
ROLLBACK;
