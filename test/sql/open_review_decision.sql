-- A trusted adapter persists the ordered request as removable content.
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_content_bodies VALUES
  ('red',pg_temp.id(95210),'[["draft","cite evidence"],["revised draft","more evidence"]]'),
  ('red',pg_temp.id(95211),'{"accept":1}'),
  ('red',pg_temp.id(95212),'{"stop":true}');
INSERT INTO agent_sessions(organization,id,created_by) VALUES('red',pg_temp.id(95201),'lee');
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(95200),pg_temp.id(401),2,lease_until FROM agent_run_trees
    WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(95200),pg_temp.id(95201),agent_ref,agent_name,'review-v1',
    pg_temp.id(95202),pg_temp.id(95200),0,agent_path,agent_refs,'running',started_by,started_by_roles,
    limits,mode,driver FROM agent_runs WHERE organization='red' AND id=pg_temp.id(8200);
INSERT INTO agent_feeds(organization,id,root_run_id) VALUES('red',pg_temp.id(95203),pg_temp.id(95200));
SELECT FROM agent_open_decision('red',pg_temp.id(95200),pg_temp.id(401),2,pg_temp.id(95202),pg_temp.id(95204),
  ROW(pg_temp.id(95205),pg_temp.id(95206),'question',NULL,pg_temp.id(95210),
    NULL,NULL,NULL,'editor',NULL,NULL,NULL,pg_temp.id(95207))::agent_decision_proposal,'{}',
  ROW(pg_temp.id(95208),pg_temp.id(95203),'lee',NULL)::agent_opening_event);
SELECT FROM agent_start_workflow_observation('red',pg_temp.id(95200),pg_temp.id(401),2,pg_temp.id(95204),
  '["review/round-2/decision"]',pg_temp.id(95210),ROW('question',NULL,NULL,pg_temp.id(95205),NULL,NULL,NULL));
COMMIT;
