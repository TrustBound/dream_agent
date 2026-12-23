BEGIN;
SET LOCAL ROLE fixture_writer;
SET LOCAL dream_agent.organization = 'red';
WITH available AS (
  SELECT root_run_id FROM agent_run_trees
    WHERE organization = 'red' AND root_run_id = pg_temp.id(10) FOR UPDATE SKIP LOCKED
), ordered AS (
  SELECT id FROM agent_sessions
    WHERE organization = 'red' AND id = pg_temp.id(1) FOR UPDATE SKIP LOCKED
)
SELECT EXISTS (SELECT FROM available),
       EXISTS (SELECT FROM ordered),
       EXISTS (SELECT FROM agent_steps WHERE organization = 'red'
               AND session_id = pg_temp.id(1) AND sequence = 4 AND run_id = pg_temp.id(10));
COMMIT;
