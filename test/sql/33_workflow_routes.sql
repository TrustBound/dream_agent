SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version)=ARRAY[33],
  'workflow route schema version');
SELECT pg_temp.verify(row_security_active('agent_workflow_routes'),'owner is subject to route isolation');
GRANT SELECT,INSERT,UPDATE,DELETE ON agent_workflow_routes TO fixture_writer;
RESET ROLE;
SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by,input_order) VALUES('red',pg_temp.id(23001),'lee','shared');
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(23000),pg_temp.id(401),2,lease_until FROM agent_run_trees
    WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(23000),pg_temp.id(23001),agent_ref,agent_name,'desk-v1',
    pg_temp.id(23002),pg_temp.id(23000),0,agent_path,agent_refs,'running',started_by,started_by_roles,
    limits,mode,driver FROM agent_runs WHERE organization='red' AND id=pg_temp.id(8200);
SELECT FROM agent_start_step('red',pg_temp.id(23000),pg_temp.id(401),2,'workflow_step',NULL,
  '[["1/choice"]]',pg_temp.id(23003),'{}');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_start_workflow_child('red',pg_temp.id(23000),pg_temp.id(401),2,
  pg_temp.id(23002),'[["1/choice"]]','[["1/choice"],null]',ROW(pg_temp.id(23100),pg_temp.id(23101),
    pg_temp.id(23102),pg_temp.id(72),'classify','router-v1','shared',pg_temp.id(23103))::agent_helper_start);
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_finish_step('red',pg_temp.id(23000),pg_temp.id(401),2,3,NULL,'{}','{}','{}','{}');
SELECT FROM agent_finish_step('red',pg_temp.id(23100),pg_temp.id(401),2,1,NULL,'{}','{}','{}','{}');
SELECT FROM agent_start_step('red',pg_temp.id(23100),pg_temp.id(401),2,'run_finished',NULL,NULL,NULL,'{}');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_finish_step('red',pg_temp.id(23100),pg_temp.id(401),2,2,pg_temp.id(23104),'{}','{}','{}','{}');
UPDATE agent_runs SET status='finished',run_version=pg_temp.id(23105),finished_at=now()
  WHERE organization='red' AND id=pg_temp.id(23100);
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_finish_workflow_child('red',pg_temp.id(23000),pg_temp.id(401),2,
  pg_temp.id(23002),'[["1/choice"]]','[["1/choice"],null]',pg_temp.id(23100),pg_temp.id(23105),2,'{}','{}','{}');
SELECT FROM agent_finish_step('red',pg_temp.id(23000),pg_temp.id(401),2,1,pg_temp.id(23104),'{}','{}','{}','{}');
INSERT INTO agent_definitions VALUES
  ('red',pg_temp.id(72),'router-v1',pg_temp.id(23005)),
  ('red',pg_temp.id(73),'desk-v1',pg_temp.id(23006)),
  ('red',pg_temp.id(73),'desk-v2',pg_temp.id(23007));
COMMIT;

CREATE FUNCTION pg_temp.choose_desk(choice integer, version text) RETURNS agent_steps LANGUAGE sql AS $$
  SELECT agent_save_workflow_route('red',pg_temp.id(23000),pg_temp.id(401),2,pg_temp.id(23002),
    '[["1/choice"],null]',pg_temp.id(72),'router-v1',pg_temp.id(choice),'[["1"]]','[["1"],null]',
    pg_temp.id(73),version,pg_temp.id(23008))
$$;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT pg_temp.choose_desk(23103,'desk-v1')$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.choose_desk(23104,'absent')$q$,'23503');
SELECT FROM pg_temp.choose_desk(23104,'desk-v2');
ROLLBACK;

BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_workflow_routes),'rollback releases the selection and target plan');
SELECT FROM pg_temp.choose_desk(23104,'desk-v1');
SELECT pg_temp.reject($q$SELECT agent_start_workflow_child('red',pg_temp.id(23000),pg_temp.id(401),2,
  pg_temp.id(23002),'[["1"]]','[["1"],null]',ROW(pg_temp.id(23200),pg_temp.id(23201),
    pg_temp.id(23202),pg_temp.id(73),'support','desk-v1','shared',pg_temp.id(23203))::agent_helper_start)$q$,'55000');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT pg_temp.choose_desk(23104,'desk-v2')$q$,'23505');
UPDATE agent_run_trees SET owner=pg_temp.id(403),generation=3 WHERE root_run_id=pg_temp.id(23000);
COMMIT;
RESET ROLE;
