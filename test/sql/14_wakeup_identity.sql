SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[14],
                      'wake identity schema version');
RESET ROLE;
CREATE FUNCTION pg_temp.work(trigger_number integer, target_number integer, reason text)
RETURNS agent_work_target LANGUAGE sql AS $$
  SELECT ROW(pg_temp.id(trigger_number),pg_temp.id(target_number),reason)::agent_work_target
$$;

SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((agent_enqueue_wakeup(
  'red',pg_temp.work(7100,7110,'timer'),pg_temp.id(10),'2026-12-01 10:00:00+00')).disposition='ready',
  'new work starts ready');
SELECT agent_enqueue_wakeup('red',pg_temp.work(7100,7111,'timer'),pg_temp.id(10),now());
SELECT agent_enqueue_wakeup('red',pg_temp.work(7101,7110,'report'),pg_temp.id(10),now());
SELECT agent_enqueue_wakeup('red',pg_temp.work(7102,7112,'message'),NULL,now());
SELECT pg_temp.reject($q$SELECT agent_enqueue_wakeup(
  'red',pg_temp.work(7100,7110,'other'),pg_temp.id(10),now())$q$, '23505');
SELECT pg_temp.reject($q$SELECT agent_enqueue_wakeup(
  'red',pg_temp.work(7100,7110,'timer'),pg_temp.id(10),now())$q$, '23505');
SELECT pg_temp.reject($q$SELECT agent_enqueue_wakeup(
  'red',pg_temp.work(7103,7110,'timer'),pg_temp.id(20),now())$q$, '23503');
SELECT pg_temp.reject($q$SELECT agent_enqueue_wakeup(
  'blue',pg_temp.work(7100,7110,'timer'),pg_temp.id(20),now())$q$, '42501');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'blue';
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_wakeups WHERE trigger_id=pg_temp.id(7100)),
                      'red work remains private');
SELECT agent_enqueue_wakeup('blue',pg_temp.work(7100,7110,'timer'),pg_temp.id(20),now());
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT array_agg(cause ORDER BY trigger_id,target_id)
   FROM agent_ready_wakeups() WHERE root_run_id=pg_temp.id(10)
   AND trigger_id IN (pg_temp.id(7100),pg_temp.id(7101))) = ARRAY['timer','timer','report'],
   'one tree retains separate triggers and targets across commit');
SELECT pg_temp.verify((SELECT root_run_id IS NULL FROM agent_ready_wakeups()
   WHERE trigger_id=pg_temp.id(7102)), 'target precedes its tree');
UPDATE agent_wakeups SET root_run_id=pg_temp.id(10) WHERE trigger_id=pg_temp.id(7102);
UPDATE agent_wakeups SET disposition='claimed',claimed_generation=2
  WHERE trigger_id=pg_temp.id(7100) AND target_id=pg_temp.id(7110);
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT root_run_id=pg_temp.id(10) AND cause='timer'
  AND accepted_at='2026-12-01 10:00:00+00' AND disposition='claimed' AND claimed_generation=2
  FROM agent_wakeups WHERE trigger_id=pg_temp.id(7100) AND target_id=pg_temp.id(7110)),
  'claim preserves original cause and acceptance');
SELECT pg_temp.verify((SELECT array_agg(target_id) FROM agent_ready_wakeups()
  WHERE trigger_id=pg_temp.id(7100))=ARRAY[pg_temp.id(7111)],'sibling remains ready');
SELECT pg_temp.reject($q$UPDATE agent_wakeups SET root_run_id=pg_temp.id(12)
  WHERE trigger_id=pg_temp.id(7102)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_wakeups SET root_run_id=NULL
  WHERE trigger_id=pg_temp.id(7102)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_wakeups SET cause='different'
  WHERE trigger_id=pg_temp.id(7102)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_wakeups SET target_id=pg_temp.id(7113)
  WHERE trigger_id=pg_temp.id(7102)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_wakeups SET trigger_id=pg_temp.id(7104)
  WHERE trigger_id=pg_temp.id(7102)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_wakeups SET accepted_at='2020-01-01'
  WHERE trigger_id=pg_temp.id(7102)$q$, '23514');
SELECT agent_enqueue_wakeup('red',pg_temp.work(7105,7112,'report'),pg_temp.id(10),now());
ROLLBACK;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_wakeups WHERE trigger_id=pg_temp.id(7105)),
                      'aborted transaction leaves no target');
COMMIT;
RESET ROLE;

BEGIN;
GRANT DELETE, TRUNCATE ON agent_wakeups TO agent_runtime;
SET LOCAL ROLE agent_runtime;
SET LOCAL dream_agent.scope = 'runtime';
SELECT pg_temp.verify((SELECT array_agg(organization ORDER BY organization) FROM agent_wakeups
  WHERE trigger_id=pg_temp.id(7100) AND target_id=pg_temp.id(7110))=ARRAY['blue','red'],
  'equal trigger and target identifiers in independent scopes');
SELECT pg_temp.reject($q$UPDATE agent_wakeups SET organization='blue'
  WHERE trigger_id=pg_temp.id(7102)$q$, '23514');
SELECT pg_temp.reject($q$DELETE FROM agent_wakeups WHERE trigger_id=pg_temp.id(7102)$q$, '23514');
SELECT pg_temp.reject('TRUNCATE agent_wakeups','23514');
ROLLBACK;
\echo 'Verified scoped wake identities, multiple targets, deferred tree binding, durable claims and rollback'
