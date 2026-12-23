SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[11],
                      'provider reference schema version');
RESET ROLE;
GRANT SELECT,INSERT,UPDATE,DELETE ON agent_provider_states TO fixture_writer;
SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
INSERT INTO agent_sessions (organization,id,created_by,input_order)
  VALUES ('red',pg_temp.id(4000),'lee','shared');
INSERT INTO agent_run_trees (organization,root_run_id,owner,generation,lease_until)
  VALUES ('red',pg_temp.id(4010),pg_temp.id(4020),1,'infinity');
INSERT INTO agent_runs (organization,id,session_id,agent_ref,agent_name,definition_version,
  run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
  limits,mode,driver)
  VALUES ('red',pg_temp.id(4010),pg_temp.id(4000),pg_temp.id(70),'provider','v1',
    pg_temp.id(4030),pg_temp.id(4010),0,'provider',ARRAY[pg_temp.id(70)],'running',
    'lee','{}','{}','explicit','manual');

SELECT pg_temp.reject($q$SELECT agent_save_provider_state('red',pg_temp.id(4010),pg_temp.id(4020),
  1,pg_temp.id(4030),pg_temp.id(4030),pg_temp.id(4040),'openai','reader','resp','{a}','[]')$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_save_provider_state('red',pg_temp.id(4010),pg_temp.id(4020),
  1,pg_temp.id(4030),pg_temp.id(4031),pg_temp.id(4040),'openai','reader','resp','{}','[]')$q$,'23514');
SELECT pg_temp.reject($q$SELECT agent_save_provider_state('red',pg_temp.id(4010),pg_temp.id(4020),
  1,pg_temp.id(4030),pg_temp.id(4031),pg_temp.id(4040),'openai','reader','resp','{a}',
  '[{"call_id":"c","name":"lookup","arguments":"private"}]')$q$,'23514');
SELECT pg_temp.reject($q$SELECT agent_save_provider_state('red',pg_temp.id(4010),pg_temp.id(4020),
  1,pg_temp.id(4030),pg_temp.id(4031),pg_temp.id(4040),'openai','reader','resp','{a}',
  '[{"call_id":"c","name":"lookup"},{"call_id":"c","name":"other"}]')$q$,'23514');
SELECT agent_save_provider_state('red',pg_temp.id(4010),pg_temp.id(4020),1,
  pg_temp.id(4030),pg_temp.id(4031),pg_temp.id(4040),'openai','reader','resp','{a,b}',
  '[{"call_id":"c","name":"lookup"}]');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'blue';
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_provider_states),'foreign provider state hidden');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_load_provider_state('red',pg_temp.id(4010),
  pg_temp.id(4031),'openai','reader','{a,b}')),'foreign reference hidden');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT state_ref=pg_temp.id(4040) AND response_id='resp'
  AND pending='[{"call_id":"c","name":"lookup"}]'::jsonb AND sources='{a,b}'::text[]
  FROM agent_load_provider_state('red',pg_temp.id(4010),pg_temp.id(4031),'openai','reader','{a,b}')),
  'authorized continuation survives transaction boundary');
SELECT pg_temp.verify(NOT EXISTS (
  SELECT FROM (VALUES ('other','reader','{a,b}'),('openai','other','{a,b}'),
    ('openai','reader','{b,a}'),('openai','reader','{b}')) k(provider,scope,sources)
  CROSS JOIN LATERAL agent_load_provider_state('red',pg_temp.id(4010),pg_temp.id(4031),
      k.provider,k.scope,k.sources::text[])),'foreign provider, scope or mismatched sources refused');
SELECT pg_temp.reject($q$UPDATE agent_provider_states SET response_id='rewritten'$q$,'23514');
SELECT pg_temp.reject($q$UPDATE agent_runs SET provider_state_ref=NULL
  WHERE organization='red' AND id=pg_temp.id(4010)$q$,'23514');

UPDATE agent_run_trees SET owner=pg_temp.id(4021),generation=2 WHERE root_run_id=pg_temp.id(4010);
SELECT pg_temp.reject($q$SELECT agent_clear_provider_state('red',pg_temp.id(4010),pg_temp.id(4020),
  1,pg_temp.id(4031),pg_temp.id(4032))$q$,'55000');
SAVEPOINT before_clear;
SELECT agent_clear_provider_state('red',pg_temp.id(4010),pg_temp.id(4021),
  2,pg_temp.id(4031),pg_temp.id(4032));
ROLLBACK TO before_clear;
SELECT pg_temp.verify(EXISTS (SELECT FROM agent_load_provider_state('red',pg_temp.id(4010),
  pg_temp.id(4031),'openai','reader','{a,b}')),'rollback preserved the binding');
SELECT agent_clear_provider_state('red',pg_temp.id(4010),pg_temp.id(4021),
  2,pg_temp.id(4031),pg_temp.id(4032));
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_load_provider_state('red',pg_temp.id(4010),
  pg_temp.id(4032),'openai','reader','{a,b}')),'cleared reference is unavailable');
SELECT pg_temp.reject($q$UPDATE agent_runs SET provider_state_ref=pg_temp.id(4040),
  run_version=pg_temp.id(4033) WHERE organization='red' AND id=pg_temp.id(4010)$q$,'23514');
SELECT pg_temp.reject($q$SELECT agent_save_provider_state('red',pg_temp.id(4010),pg_temp.id(4020),
  1,pg_temp.id(4032),pg_temp.id(4033),pg_temp.id(4041),'openai','reader','stale','{a,b}','[]')$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_save_provider_state('red',pg_temp.id(4010),pg_temp.id(4021),
  2,pg_temp.id(4031),pg_temp.id(4033),pg_temp.id(4041),'openai','reader','stale','{a,b}','[]')$q$,'55000');
SELECT pg_temp.reject($q$SELECT agent_save_provider_state('red',pg_temp.id(4010),pg_temp.id(4021),
  2,pg_temp.id(4032),pg_temp.id(4033),pg_temp.id(4041),'openai','reader','resp','{a,b}','[]')$q$,'23505');
SELECT pg_temp.reject($q$SELECT agent_save_provider_state('red',pg_temp.id(4010),pg_temp.id(4021),
  2,pg_temp.id(4032),pg_temp.id(4033),pg_temp.id(4041),'openai','changed','resp','{a,b}','[]')$q$,'23505');
SELECT agent_save_provider_state('red',pg_temp.id(4010),pg_temp.id(4021),
  2,pg_temp.id(4032),pg_temp.id(4033),pg_temp.id(4041),'openai','reader','new','{a,b}','[]');
SELECT pg_temp.verify((SELECT response_id='new' FROM agent_load_provider_state('red',
  pg_temp.id(4010),pg_temp.id(4033),'openai','reader','{a,b}')),'new context may start after clearing');
COMMIT;
RESET ROLE;
\echo 'Verified provider references, audience changes, rollback, takeover and clearing'
