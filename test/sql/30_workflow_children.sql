SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version)=ARRAY[30],
  'versioned workflow child schema');
SELECT pg_temp.verify(row_security_active('agent_workflow_children'),'workflow isolation applies to the owner');
GRANT SELECT,INSERT,UPDATE,DELETE ON agent_workflow_children TO fixture_writer;
RESET ROLE;
SET ROLE fixture_writer;

CREATE FUNCTION pg_temp.begin_child(slot text, child integer, generation bigint) RETURNS agent_steps LANGUAGE sql AS $$
  SELECT agent_start_workflow_child('red',pg_temp.id(19000),pg_temp.id(401),generation,
    pg_temp.id(19002),'["research"]',slot,
    ROW(pg_temp.id(child),pg_temp.id(child+1),pg_temp.id(child+2),pg_temp.id(72),
      'researcher','v2','shared',pg_temp.id(child+3))::agent_helper_start)
$$;

BEGIN;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by,input_order) VALUES('red',pg_temp.id(19001),'lee','shared');
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(19000),pg_temp.id(401),2,lease_until FROM agent_run_trees
    WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(19000),pg_temp.id(19001),agent_ref,agent_name,'report-v1',
    pg_temp.id(19002),pg_temp.id(19000),0,agent_path,agent_refs,'running',started_by,started_by_roles,
    limits,mode,driver FROM agent_runs WHERE organization='red' AND id=pg_temp.id(8200);
SELECT FROM agent_start_step('red',pg_temp.id(19000),pg_temp.id(401),2,'workflow_step',NULL,
  '["research"]',pg_temp.id(19003),'{}');
SELECT pg_temp.reject($q$SELECT pg_temp.begin_child('["research",0]',19100,2)$q$,'55000');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT pg_temp.begin_child('["research",0]',19100,1)$q$,'55000');
SELECT pg_temp.verify((SELECT workflow_key='["research",0]' AND definition_version='report-v1'
  AND payload_ref=pg_temp.id(19103) FROM pg_temp.begin_child('["research",0]',19100,2)),
  'slot committed with the selected input and parent definition');
SELECT pg_temp.reject($q$SELECT pg_temp.begin_child('["research",0]',19300,2)$q$,'23505');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_sessions WHERE id=pg_temp.id(19301)),
  'duplicate admission leaves no extra child');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_finish_step('red',pg_temp.id(19000),pg_temp.id(401),2,3,NULL,'{}','{}','{}','{}');
SELECT FROM agent_finish_step('red',pg_temp.id(19100),pg_temp.id(401),2,1,NULL,'{}','{}','{}','{}');
UPDATE agent_runs SET status='waiting',run_version=pg_temp.id(19104) WHERE organization='red' AND id=pg_temp.id(19100);
SELECT FROM pg_temp.begin_child('["research",1]',19200,2);
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_finish_step('red',pg_temp.id(19000),pg_temp.id(401),2,5,NULL,'{}','{}','{}','{}');
SELECT FROM agent_finish_step('red',pg_temp.id(19200),pg_temp.id(401),2,1,NULL,'{}','{}','{}','{}');
SELECT FROM agent_start_step('red',pg_temp.id(19200),pg_temp.id(401),2,'run_finished',NULL,NULL,NULL,'{}');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_finish_step('red',pg_temp.id(19200),pg_temp.id(401),2,2,pg_temp.id(19204),'{}','{}','{}','{}');
UPDATE agent_runs SET status='finished',run_version=pg_temp.id(19205),finished_at=now()
  WHERE organization='red' AND id=pg_temp.id(19200);
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT agent_finish_workflow_child('red',pg_temp.id(19000),pg_temp.id(401),2,
  pg_temp.id(19002),'["research"]','["research",0]',pg_temp.id(19200),pg_temp.id(19205),2,
  '{}','{}','{}')$q$,'55000');
SELECT pg_temp.verify((SELECT result_ref=pg_temp.id(19204) AND state='finished'
  FROM agent_finish_workflow_child('red',pg_temp.id(19000),pg_temp.id(401),2,
    pg_temp.id(19002),'["research"]','["research",1]',pg_temp.id(19200),pg_temp.id(19205),2,
    '{}','{}','{}')), 'record the second result while its sibling is still waiting');
UPDATE agent_run_trees SET generation=generation+1,owner=pg_temp.id(403)
  WHERE organization='red' AND root_run_id=pg_temp.id(19000);
COMMIT;
RESET ROLE;

-- An acknowledged first stage and a second child admitted before worker loss.
SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by,input_order) VALUES('red',pg_temp.id(22001),'lee','shared');
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(22000),pg_temp.id(401),2,lease_until FROM agent_run_trees
    WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(22000),pg_temp.id(22001),agent_ref,agent_name,'summary-v1',
    pg_temp.id(22002),pg_temp.id(22000),0,agent_path,agent_refs,'running',started_by,started_by_roles,
    limits,mode,driver FROM agent_runs WHERE organization='red' AND id=pg_temp.id(8200);
SELECT FROM agent_start_step('red',pg_temp.id(22000),pg_temp.id(401),2,'workflow_step',NULL,
  '[["1"]]',pg_temp.id(22003),'{}');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_start_workflow_child('red',pg_temp.id(22000),pg_temp.id(401),2,
  pg_temp.id(22002),'[["1"]]','[["1"],null]',ROW(pg_temp.id(22100),pg_temp.id(22101),
    pg_temp.id(22102),pg_temp.id(72),'count','measure-v1','shared',pg_temp.id(22103))::agent_helper_start);
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_finish_step('red',pg_temp.id(22000),pg_temp.id(401),2,3,NULL,'{}','{}','{}','{}');
SELECT FROM agent_finish_step('red',pg_temp.id(22100),pg_temp.id(401),2,1,NULL,'{}','{}','{}','{}');
SELECT FROM agent_start_step('red',pg_temp.id(22100),pg_temp.id(401),2,'run_finished',NULL,NULL,NULL,'{}');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_finish_step('red',pg_temp.id(22100),pg_temp.id(401),2,2,pg_temp.id(22104),'{}','{}','{}','{}');
UPDATE agent_runs SET status='finished',run_version=pg_temp.id(22105),finished_at=now()
  WHERE organization='red' AND id=pg_temp.id(22100);
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_finish_workflow_child('red',pg_temp.id(22000),pg_temp.id(401),2,
  pg_temp.id(22002),'[["1"]]','[["1"],null]',pg_temp.id(22100),pg_temp.id(22105),2,'{}','{}','{}');
SELECT FROM agent_finish_step('red',pg_temp.id(22000),pg_temp.id(401),2,1,pg_temp.id(22104),'{}','{}','{}','{}');
SELECT FROM agent_start_step('red',pg_temp.id(22000),pg_temp.id(401),2,'workflow_step',NULL,
  '[["2"]]',pg_temp.id(22004),'{}');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_start_workflow_child('red',pg_temp.id(22000),pg_temp.id(401),2,
  pg_temp.id(22002),'[["2"]]','[["2"],null]',ROW(pg_temp.id(22200),pg_temp.id(22201),
    pg_temp.id(22202),pg_temp.id(73),'describe','describe-v1','shared',pg_temp.id(22104))::agent_helper_start);
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
UPDATE agent_run_trees SET generation=generation+1,owner=pg_temp.id(403)
  WHERE organization='red' AND root_run_id=pg_temp.id(22000);
COMMIT;
RESET ROLE;
