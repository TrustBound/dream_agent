BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by) VALUES('red',pg_temp.id(36001),'lee');
INSERT INTO agent_run_trees(organization,root_run_id,generation)
  VALUES('red',pg_temp.id(36000),0);
SELECT agent_claim_tree('red',pg_temp.id(36000),pg_temp.id(3031),9007199254740993);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(36000),pg_temp.id(36001),pg_temp.id(36003),'worker','v1',
    pg_temp.id(36002),pg_temp.id(36000),0,agent_path,ARRAY[pg_temp.id(36003)],'running',
    started_by,started_by_roles,limits,mode,driver FROM agent_runs
    WHERE organization='red' AND id=pg_temp.id(30000);
INSERT INTO agent_feeds(organization,id,root_run_id) VALUES ('red',pg_temp.id(36004),pg_temp.id(36000));
SELECT agent_start_step('red',pg_temp.id(36000),pg_temp.id(3031),1,'model_call',NULL,NULL,NULL,
  ARRAY[ROW(pg_temp.id(36100),'example','small')::agent_billable_dispatch]);
SELECT agent_start_step('red',pg_temp.id(36000),pg_temp.id(3031),1,'run_finished',NULL,NULL,NULL,'{}');
CREATE FUNCTION pg_temp.terminal(g bigint) RETURNS agent_batch_finish LANGUAGE sql AS $$
  SELECT ROW('red',pg_temp.id(36000),pg_temp.id(3031),g,2,pg_temp.id(36005),
    '{}','{}','{}','{}')::agent_batch_finish
$$;
SELECT pg_temp.reject($q$SELECT agent_complete_run(pg_temp.terminal(1),pg_temp.id(36002),pg_temp.id(36006))$q$,'55000');
COMMIT;

BEGIN;
SET LOCAL ROLE fixture_migrator;
CREATE FUNCTION pg_temp.expire_on_completion() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  UPDATE agent_run_trees SET lease_until='-infinity'
    WHERE organization=NEW.organization AND root_run_id=NEW.root_run_id;
  RETURN NEW;
END
$$;
CREATE TRIGGER expire_on_completion AFTER UPDATE OF status ON agent_runs
  FOR EACH ROW EXECUTE FUNCTION pg_temp.expire_on_completion();
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT agent_complete_run(pg_temp.terminal(1),pg_temp.id(36007),pg_temp.id(36006))$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_complete_run(pg_temp.terminal(1),pg_temp.id(36002),pg_temp.id(36006))$q$,'55000');
SELECT pg_temp.verify((SELECT status='running' AND run_version=pg_temp.id(36002)
  FROM agent_runs WHERE id=pg_temp.id(36000)) AND (SELECT bool_and(state='started')
  FROM agent_steps WHERE run_id=pg_temp.id(36000)), 'late expiry rolls back step and version together');
ROLLBACK;
