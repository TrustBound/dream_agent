SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[27],
  'isolation probe schema version');
RESET ROLE;

SELECT pg_temp.reject('SELECT agent_probe_isolation(pg_temp.id(16000))','42501');
BEGIN;
SET LOCAL ROLE agent_runtime;
SELECT pg_temp.verify(agent_probe_isolation(pg_temp.id(16000))='isolated',
  'healthy runtime sees exactly its own probe');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_sessions),
  'a probe cannot leave the runtime scoped');
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify(agent_probe_isolation(pg_temp.id(16000))='isolated',
  'tenant check clears runtime coordination for both reads');
SELECT pg_temp.verify(current_setting('dream_agent.scope')='runtime'
  AND NOT EXISTS (SELECT FROM agent_sessions WHERE id=pg_temp.id(16000)),
  'both scope and row roll back inside a successful startup transaction');
COMMIT;

BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(agent_probe_isolation(pg_temp.id(16000))='isolated',
  'scoped writer sees the correct tenant');
SELECT pg_temp.verify(current_setting('dream_agent.organization')='red'
  AND EXISTS (SELECT FROM agent_sessions WHERE id=pg_temp.id(1)),
  'writer scope restored after success');
SELECT pg_temp.reject('SELECT agent_probe_isolation(pg_temp.id(1))','23505');
SELECT pg_temp.verify(current_setting('dream_agent.organization')='red',
  'the real database error propagates and restores the scope');
ROLLBACK;

BEGIN;
SET LOCAL ROLE fixture_migrator;
CREATE POLICY fixture_leak ON agent_sessions FOR SELECT USING (true);
SET LOCAL ROLE agent_runtime;
SELECT pg_temp.verify(agent_probe_isolation(pg_temp.id(16000))='exposed',
  'a permissive read policy exposes the test row even with forced security');
ROLLBACK;

BEGIN;
SET LOCAL ROLE fixture_migrator;
CREATE POLICY fixture_hide ON agent_sessions AS RESTRICTIVE FOR SELECT USING (false);
SET LOCAL ROLE agent_runtime;
SELECT pg_temp.verify(agent_probe_isolation(pg_temp.id(16000))='hidden',
  'a missing positive control fails preflight');
ROLLBACK;

BEGIN;
SET LOCAL ROLE fixture_migrator;
ALTER TABLE agent_sessions NO FORCE ROW LEVEL SECURITY;
SET LOCAL ROLE agent_runtime;
SELECT pg_temp.verify(agent_probe_isolation(pg_temp.id(16000))='inactive',
  'an ordinary writer still detects missing owner enforcement');
ROLLBACK;

BEGIN;
SET LOCAL ROLE fixture_migrator;
ALTER TABLE agent_sessions DISABLE ROW LEVEL SECURITY;
SET LOCAL ROLE agent_runtime;
SELECT pg_temp.verify(agent_probe_isolation(pg_temp.id(16000))='exposed',
  'disabling the policy fails the actual read');
ROLLBACK;

SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_sessions WHERE id=pg_temp.id(16000)),
  'startup probes leave no durable session');
\echo Verified runtime isolation for healthy, hidden, exposed and unforced policies
