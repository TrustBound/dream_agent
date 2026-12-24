SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[26],
  'transaction scope schema version');

-- Inspect every installed tenant table. A new unprotected one fails the
-- check even when its own fixture happens to filter by organization.
DO $test$
DECLARE
  target record;
BEGIN
  FOR target IN
    SELECT c.oid, c.relname, c.relrowsecurity, c.relforcerowsecurity, a.attnum, a.attnotnull
    FROM pg_class c LEFT JOIN pg_attribute a
      ON a.attrelid=c.oid AND a.attname='organization' AND NOT a.attisdropped
    WHERE c.relnamespace='public'::regnamespace AND c.relkind IN ('r','p')
      AND c.relname LIKE 'agent\_%' AND c.relname <> 'agent_schema_version'
  LOOP
    PERFORM pg_temp.verify(target.attnotnull AND target.relrowsecurity AND target.relforcerowsecurity
      AND row_security_active(target.oid)
      AND (SELECT array_agg(polname) FROM pg_policy WHERE polrelid=target.oid)
        = ARRAY['organization_wall']::name[]
      AND EXISTS (
        SELECT FROM pg_policy p JOIN pg_policy reference
          ON reference.polrelid='agent_sessions'::regclass AND reference.polname='organization_wall'
        WHERE p.polrelid=target.oid AND p.polcmd='*' AND p.polwithcheck IS NULL
          AND pg_get_expr(p.polqual,p.polrelid)=pg_get_expr(reference.polqual,reference.polrelid)
      ), target.relname || ' enforces its organization wall');
    PERFORM pg_temp.verify(EXISTS (
      SELECT FROM pg_constraint WHERE conrelid=target.oid AND contype IN ('p','u')
        AND target.attnum=ANY(conkey)
    ), target.relname || ' has a tenant key');
    PERFORM pg_temp.verify(NOT EXISTS (
      SELECT FROM pg_constraint f
      WHERE f.conrelid=target.oid AND f.contype='f' AND NOT EXISTS (
        SELECT FROM pg_attribute a WHERE a.attrelid=f.confrelid AND a.attname='organization'
          AND a.attnum=f.confkey[array_position(f.conkey,target.attnum)] AND NOT a.attisdropped
      )
    ), target.relname || ' pairs both organizations in every foreign key');
  END LOOP;
END
$test$;
RESET ROLE;

-- The ephemeral cluster starts as a superuser. Neither that role nor a
-- non-superuser with BYPASSRLS can stand in for the runtime or a writer.
SELECT pg_temp.reject($q$SELECT agent_use_organization('red')$q$,'42501');
CREATE ROLE fixture_bypass NOSUPERUSER BYPASSRLS;
SET ROLE fixture_bypass;
SELECT pg_temp.reject($q$SELECT agent_use_organization('red')$q$,'42501');
RESET ROLE;
DROP ROLE fixture_bypass;

-- Reuse one connection for both tenants and the coordinator. Even with
-- the scope flag set, an ordinary writer cannot read the other tenant.
SET ROLE fixture_writer;
BEGIN;
SELECT pg_temp.reject($q$SELECT agent_use_organization(NULL)$q$,'22023');
SELECT pg_temp.reject($q$SELECT agent_use_organization('')$q$,'22023');
SELECT pg_temp.reject($q$SELECT agent_use_runtime_scope()$q$,'42501');
SELECT agent_use_organization('red');
SET LOCAL dream_agent.scope = 'runtime';
SELECT pg_temp.verify((SELECT array_agg(id) FROM agent_sessions
  WHERE id IN (pg_temp.id(1),pg_temp.id(3)))=ARRAY[pg_temp.id(1)], 'writer reads only red');
SELECT pg_temp.reject($q$INSERT INTO agent_sessions(id,organization,created_by,input_order)
  VALUES(pg_temp.id(15000),'blue','lee','shared')$q$, '42501');
INSERT INTO agent_sessions(id,organization,created_by,input_order)
  VALUES(pg_temp.id(15000),'red','lee','shared');
COMMIT;

BEGIN;
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_sessions), 'writer scope expired on commit');
SELECT agent_use_organization('blue');
WITH changed AS (
  UPDATE agent_sessions SET created_by='changed'
    WHERE id IN (pg_temp.id(3),pg_temp.id(15000)) RETURNING id
)
SELECT pg_temp.verify(array_agg(id)=ARRAY[pg_temp.id(3)], 'only blue changed') FROM changed;
ROLLBACK;
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_sessions), 'writer scope expired on rollback');

RESET ROLE;
BEGIN;
GRANT SELECT ON agent_fork_sources, agent_fork_edits TO agent_runtime;
SET LOCAL ROLE agent_runtime;
SELECT agent_use_organization('red');
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify(current_setting('dream_agent.organization')=''
  AND (SELECT array_agg(created_by ORDER BY id) FROM agent_sessions
    WHERE id IN (pg_temp.id(3),pg_temp.id(15000)))=ARRAY['kim','lee'],
    'coordinator sees committed records across both organizations');
SELECT pg_temp.reject($q$INSERT INTO agent_sessions(id,organization,created_by,input_order,forked_from,forked_at_sequence)
  VALUES(pg_temp.id(15001),'blue','sam','shared',pg_temp.id(15000),0)$q$, '23503');
SELECT pg_temp.verify(EXISTS (SELECT FROM agent_load_history(
  'blue',pg_temp.id(3),ARRAY[pg_temp.id(20)])) AND NOT EXISTS (SELECT FROM agent_load_history(
  'red',pg_temp.id(3),ARRAY[pg_temp.id(20)])), 'runtime history still honors its tenant');
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(current_setting('dream_agent.scope')=''
  AND (SELECT array_agg(id) FROM agent_sessions WHERE id IN (pg_temp.id(3),pg_temp.id(15000)))
    =ARRAY[pg_temp.id(3)], 'narrowing scope removes runtime access');
ROLLBACK;

SET ROLE agent_runtime;
BEGIN;
SELECT agent_use_runtime_scope();
SELECT pg_temp.verify(EXISTS (SELECT FROM agent_sessions WHERE id=pg_temp.id(15000)),
  'trusted coordination can reopen');
ROLLBACK;
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_sessions), 'rollback cleared coordination scope');
-- The coordinator writes a mixed batch. Subsequent tenant reads must
-- see only their own new positions and private result references.
CALL agent_commit_journal(ARRAY[
  ROW('red',pg_temp.id(3010),pg_temp.id(3031),1,'notice',NULL,NULL,pg_temp.id(15010),'{}')::agent_batch_start,
  ROW('blue',pg_temp.id(3020),pg_temp.id(3031),2,'notice',NULL,NULL,pg_temp.id(15011),'{}')::agent_batch_start
], '{}', NULL, NULL);
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_sessions), 'journal commit cleared coordination scope');
BEGIN;
SELECT agent_use_runtime_scope();
SELECT pg_temp.reject($q$SELECT agent_flush_journal('{}', ARRAY[
  ROW('red',pg_temp.id(3020),pg_temp.id(3031),2,1,NULL,'{}','{}','{}','{}')::agent_batch_finish
])$q$, '55000');
SELECT pg_temp.verify(cardinality(finished)=2, 'complete both committed steps')
FROM agent_flush_journal('{}', ARRAY(
  SELECT ROW(organization,run_id,pg_temp.id(3031),CASE organization WHEN 'red' THEN 1 ELSE 2 END,
    sequence,payload_ref,'{}','{}','{}','{}')::agent_batch_finish
  FROM agent_steps WHERE payload_ref IN (pg_temp.id(15010),pg_temp.id(15011))
));
COMMIT;

SET ROLE fixture_writer;
BEGIN;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT array_agg(result_ref) FROM agent_steps
  WHERE result_ref IN (pg_temp.id(15010),pg_temp.id(15011)))=ARRAY[pg_temp.id(15010)],
  'red receives its own batch result');
COMMIT;
BEGIN;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify((SELECT array_agg(result_ref) FROM agent_steps
  WHERE result_ref IN (pg_temp.id(15010),pg_temp.id(15011)))=ARRAY[pg_temp.id(15011)],
  'blue receives its own batch result');
COMMIT;
RESET ROLE;
\echo 'Verified tenant keys, transaction-local switching and runtime scope on a reused connection'
