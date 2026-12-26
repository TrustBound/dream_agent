BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.reject($q$SELECT FROM agent_start_workflow_observation('red',pg_temp.id(24000),pg_temp.id(401),2,
  pg_temp.id(24020),'["report/lua/3"]',pg_temp.id(24031),
  ROW('note',NULL,NULL,NULL,NULL,NULL,NULL))$q$,'55000');
SELECT pg_temp.reject($q$SELECT FROM agent_start_workflow_observation('red',pg_temp.id(24000),pg_temp.id(403),3,
  pg_temp.id(24020),'["report/lua/3"]',pg_temp.id(24031),
  ROW('note',pg_temp.id(24005),NULL,NULL,NULL,NULL,NULL))$q$,'23514');
SELECT FROM agent_start_workflow_observation('red',pg_temp.id(24000),pg_temp.id(403),3,
  pg_temp.id(24020),'["report/lua/3"]',pg_temp.id(24031),
  ROW('note',NULL,NULL,NULL,NULL,NULL,NULL));
SELECT pg_temp.reject($q$SELECT FROM agent_start_workflow_observation('red',pg_temp.id(24000),pg_temp.id(403),3,
  pg_temp.id(24020),'["report/lua/3"]',pg_temp.id(24031),
  ROW('note',NULL,NULL,NULL,NULL,NULL,NULL))$q$,'23505');
SELECT pg_temp.verify((SELECT count(*)=1 FROM agent_workflow_observations o
  JOIN agent_steps s USING(organization,session_id,run_id,sequence)
  WHERE o.kind='note' AND s.payload_ref=pg_temp.id(24031) AND s.workflow_key='["report/lua/3"]'),
  'a replay cannot append the same note twice');
ROLLBACK;
