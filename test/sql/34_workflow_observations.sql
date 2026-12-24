SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version)=ARRAY[34],
  'workflow observations schema version');
SELECT pg_temp.verify(row_security_active('agent_workflow_observations'),'tenant isolation for the table owner');
GRANT SELECT,INSERT,UPDATE,DELETE ON agent_workflow_observations TO fixture_writer;
RESET ROLE;
SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by,input_order) VALUES('red',pg_temp.id(24001),'lee','shared');
INSERT INTO agent_run_trees(organization,root_run_id,owner,generation,lease_until)
  SELECT organization,pg_temp.id(24000),pg_temp.id(401),2,lease_until FROM agent_run_trees
    WHERE organization='red' AND root_run_id=pg_temp.id(8200);
INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,limits,mode,driver)
  SELECT organization,pg_temp.id(24000),pg_temp.id(24001),agent_ref,agent_name,'review-v1',
    pg_temp.id(24002),pg_temp.id(24000),0,agent_path,agent_refs,'running',started_by,started_by_roles,
    limits,mode,driver FROM agent_runs WHERE organization='red' AND id=pg_temp.id(8200);
INSERT INTO agent_feeds(organization,id,root_run_id) VALUES('red',pg_temp.id(24003),pg_temp.id(24000));
CREATE FUNCTION pg_temp.observe(key text, request integer, fact agent_observation)
RETURNS agent_steps LANGUAGE sql AS $$
  SELECT agent_start_workflow_observation('red',pg_temp.id(24000),pg_temp.id(401),2,
    pg_temp.id(24002),key,pg_temp.id(request),fact)
$$;
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM pg_temp.observe('["observed"]',24004,ROW('clock',pg_temp.id(24005),NULL,NULL,NULL,NULL,NULL));
ROLLBACK;

BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_workflow_observations)
  AND NOT EXISTS(SELECT FROM agent_steps WHERE run_id=pg_temp.id(24000)), 'rollback removes the original sample and slot');
SELECT FROM pg_temp.observe('["observed"]',24004,ROW('clock',pg_temp.id(24005),NULL,NULL,NULL,NULL,NULL));
SELECT FROM pg_temp.observe('["sample"]',24006,ROW('random',pg_temp.id(24007),NULL,NULL,NULL,NULL,NULL));
SELECT pg_temp.reject($q$SELECT FROM pg_temp.observe('["sample"]',24008,
  ROW('clock',pg_temp.id(24009),NULL,NULL,NULL,NULL,NULL))$q$,'23505');
SELECT pg_temp.reject($q$SELECT FROM pg_temp.observe('["other"]',24008,
  ROW('random',NULL,NULL,NULL,NULL,NULL,NULL))$q$,'23514');
INSERT INTO agent_action_revisions(organization,action_ref,revision,details_ref)
  VALUES('red',pg_temp.id(24010),pg_temp.id(24011),pg_temp.id(24012));
SELECT FROM pg_temp.observe('["write"]',24012,ROW('tool',NULL,NULL,NULL,
  pg_temp.id(24013),pg_temp.id(24010),pg_temp.id(24011)));
SELECT pg_temp.reject($q$SELECT FROM pg_temp.observe('["different"]',24012,
  ROW('tool',NULL,NULL,NULL,pg_temp.id(24013),pg_temp.id(24010),pg_temp.id(24014)))$q$,'23503');
INSERT INTO agent_timers(organization,id,run_id,action,fire_at)
  VALUES('red',pg_temp.id(24015),pg_temp.id(24000),'wake_run','2026-12-26 11:32:00+00');
SELECT FROM pg_temp.observe('["follow-up"]',24016,ROW('delay',NULL,pg_temp.id(24015),NULL,NULL,NULL,NULL));
SELECT pg_temp.reject($q$SELECT FROM pg_temp.observe('["another"]',24016,
  ROW('delay',NULL,pg_temp.id(24015),NULL,NULL,NULL,NULL))$q$,'23505');
SELECT pg_temp.reject($q$SELECT FROM pg_temp.observe('["another"]',24016,
  ROW('delay',NULL,pg_temp.id(24017),NULL,NULL,NULL,NULL))$q$,'23514');
COMMIT;

BEGIN;
SELECT agent_use_organization('red');
SELECT FROM agent_open_decision('red',pg_temp.id(24000),pg_temp.id(401),2,pg_temp.id(24002),pg_temp.id(24020),
  ROW(pg_temp.id(24021),pg_temp.id(24022),'question',NULL,pg_temp.id(24023),
    NULL,NULL,NULL,'review',NULL,NULL,NULL,pg_temp.id(24024))::agent_decision_proposal,'{}',
  ROW(pg_temp.id(24025),pg_temp.id(24003),'lee',NULL)::agent_opening_event);
SELECT pg_temp.reject($q$SELECT FROM pg_temp.observe('["owner"]',24023,
  ROW('question',NULL,NULL,pg_temp.id(24021),NULL,NULL,NULL))$q$,'55000');
SELECT pg_temp.reject($q$SELECT FROM agent_start_workflow_observation('red',pg_temp.id(24000),pg_temp.id(401),2,
  pg_temp.id(24020),'["owner"]',pg_temp.id(24028),
  ROW('question',NULL,NULL,pg_temp.id(24021),NULL,NULL,NULL))$q$,'23514');
SELECT FROM agent_start_workflow_observation('red',pg_temp.id(24000),pg_temp.id(401),2,pg_temp.id(24020),
  '["owner"]',pg_temp.id(24023),ROW('question',NULL,NULL,pg_temp.id(24021),NULL,NULL,NULL));
COMMIT;
BEGIN;
SELECT agent_use_organization('red');
UPDATE agent_run_trees SET owner=pg_temp.id(403),generation=3 WHERE root_run_id=pg_temp.id(24000);
COMMIT;
RESET ROLE;
