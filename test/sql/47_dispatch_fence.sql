BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT owner_id IS NULL AND generation IS NULL
  FROM agent_tool_dispatches WHERE run_id=pg_temp.id(30010)),
  'migration leaves historical ownership unknown');
INSERT INTO agent_sessions(organization,id,created_by) VALUES('red',pg_temp.id(37001),'lee');
INSERT INTO agent_run_trees(organization,root_run_id,generation)
  VALUES('red',pg_temp.id(37000),0);
SELECT agent_claim_tree('red',pg_temp.id(37000),pg_temp.id(37003),9007199254740993);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(37000),pg_temp.id(37001),pg_temp.id(37004),'worker','v1',
    pg_temp.id(37002),pg_temp.id(37000),0,agent_path,ARRAY[pg_temp.id(37004)],'running',
    started_by,started_by_roles,limits,mode,driver FROM agent_runs
    WHERE organization='red' AND id=pg_temp.id(8100);
INSERT INTO agent_action_revisions VALUES('red',pg_temp.id(37005),pg_temp.id(37006),pg_temp.id(37007));
SELECT pg_temp.reject($q$SELECT agent_start_dispatch('red',pg_temp.id(37000),pg_temp.id(37003),1,
  pg_temp.id(37002),pg_temp.id(37005),pg_temp.id(37006),pg_temp.id(37008),'wire')$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_start_dispatch('red',pg_temp.id(37000),pg_temp.id(37003),1,
  pg_temp.id(37009),pg_temp.id(37005),pg_temp.id(37006),pg_temp.id(37007),'wire')$q$,'55000');
SAVEPOINT original;
SELECT agent_start_step('red',pg_temp.id(37000),pg_temp.id(37003),1,'tool_call','wire',NULL,pg_temp.id(37007),'{}');
SELECT pg_temp.reject($q$INSERT INTO agent_tool_dispatches VALUES('red',pg_temp.id(37000),
  pg_temp.id(37001),1,pg_temp.id(37005),pg_temp.id(37006))$q$,'55000');
ROLLBACK TO original;
COMMIT;

BEGIN;
SET LOCAL ROLE fixture_migrator;
CREATE FUNCTION pg_temp.expire_during_start() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  UPDATE agent_run_trees SET lease_until='-infinity' WHERE root_run_id=pg_temp.id(37000);
  RETURN NEW;
END
$$;
CREATE TRIGGER expire_during_start AFTER INSERT ON agent_steps
  FOR EACH ROW WHEN (NEW.kind IN ('user_message','tool_call')) EXECUTE FUNCTION pg_temp.expire_during_start();
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT agent_start_dispatch('red',pg_temp.id(37000),pg_temp.id(37003),1,
  pg_temp.id(37002),pg_temp.id(37005),pg_temp.id(37006),pg_temp.id(37007),'wire')$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_start_helper('red',pg_temp.id(37000),pg_temp.id(37003),1,pg_temp.id(37002),
  ROW(pg_temp.id(37010),pg_temp.id(37011),pg_temp.id(37012),pg_temp.id(72),'research','v2',
    'per_source',pg_temp.id(37013))::agent_helper_start)$q$,'55000');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_sessions WHERE id=pg_temp.id(37011))
  AND NOT EXISTS(SELECT FROM agent_steps WHERE run_id=pg_temp.id(37000)),
  'late expiry rolls back dispatch, child session and journal');
ROLLBACK;
