BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_sessions WHERE id=pg_temp.id(37011))
  AND NOT EXISTS(SELECT FROM agent_tool_dispatches WHERE run_id=pg_temp.id(37000))
  AND NOT EXISTS(SELECT FROM agent_steps WHERE run_id=pg_temp.id(37000)),
  'old owner committed neither dispatch nor helper');
SELECT agent_start_dispatch('red',pg_temp.id(37000),pg_temp.id(37003),2,
  pg_temp.id(37002),pg_temp.id(37005),pg_temp.id(37006),pg_temp.id(37007),'new-wire');
SELECT agent_start_helper('red',pg_temp.id(37000),pg_temp.id(37003),2,pg_temp.id(37002),
  ROW(pg_temp.id(37010),pg_temp.id(37011),pg_temp.id(37012),pg_temp.id(72),'research','v2',
    'per_source',pg_temp.id(37013))::agent_helper_start);
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT d.action_ref=pg_temp.id(37005) AND d.revision=pg_temp.id(37006)
  AND d.owner_id=pg_temp.id(37003) AND d.generation=2 AND s.call_id='new-wire'
  FROM agent_tool_dispatches d JOIN agent_steps s USING(organization,session_id,sequence,run_id)
  WHERE d.run_id=pg_temp.id(37000)) AND (SELECT root_run_id=pg_temp.id(37000)
  FROM agent_runs WHERE id=pg_temp.id(37010)), 'only the replacement committed the original action and child');
COMMIT;
\echo Verified dispatch and child ownership through takeover and late lease expiry
