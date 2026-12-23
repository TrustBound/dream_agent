SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[13],
                      'wake listener schema version');
RESET ROLE;

SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
INSERT INTO agent_wakeups
  (organization,trigger_id,target_id,cause,disposition,accepted_at)
  VALUES ('red',pg_temp.id(6300),pg_temp.id(6101),'test','claimed',now()),
         ('red',pg_temp.id(6300),pg_temp.id(6102),'test','ready',now());
SELECT pg_temp.verify((SELECT array_agg(target_id) FROM agent_ready_wakeups()
                       WHERE trigger_id=pg_temp.id(6300)) = ARRAY[pg_temp.id(6102)],
                       'discovery excludes claimed rows');
SET LOCAL dream_agent.organization = 'blue';
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_ready_wakeups()
                      WHERE trigger_id=pg_temp.id(6300)), 'scope discovery to the acting tenant');
SET LOCAL dream_agent.organization = '';
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_ready_wakeups()), 'no reads without a scope');
ROLLBACK;
RESET ROLE;
\echo 'Verified scope and disposition filtering on the wake-up queue'
