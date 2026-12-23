-- Inspect from a fresh connection with invoker rights. A caller can neither
-- see uncommitted completions nor spend the same session position twice.
BEGIN;
SET LOCAL ROLE agent_runtime;
SET LOCAL dream_agent.scope = 'runtime';
SELECT (SELECT count(*) FROM agent_steps WHERE state = 'started'
          AND session_id IN (pg_temp.id(3000),pg_temp.id(3001))),
       (SELECT count(*) FROM agent_steps WHERE state = 'finished'
          AND session_id IN (pg_temp.id(3000),pg_temp.id(3001))),
       (SELECT count(*) FROM agent_usage WHERE session_id IN (pg_temp.id(3000),pg_temp.id(3001))),
       (SELECT count(*) FROM agent_feed_entries WHERE feed_id = pg_temp.id(3040)),
       (SELECT count(*) FROM agent_wakeups WHERE root_run_id IN (pg_temp.id(3010),pg_temp.id(3020))),
       (SELECT count(*) FROM agent_audit WHERE run_id IN (pg_temp.id(3010),pg_temp.id(3011),pg_temp.id(3020)));
COMMIT;
