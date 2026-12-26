BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_content_records WHERE reference=pg_temp.id(99405))
 AND NOT EXISTS(SELECT FROM agent_content_sources WHERE derived_ref=pg_temp.id(99402))
 AND agent_content_available('red',pg_temp.id(99402)),
 'neither the first row nor its trigger effects survived a failed batch');
SELECT pg_temp.verify((SELECT a.event='memory.saved' AND a.outcome='saved'
 AND a.detail_ref=pg_temp.id(99401) AND position('removed passage' in to_jsonb(a)::text)=0
 AND b.reference IS NULL FROM agent_audit a JOIN agent_content_removals r
 ON (a.organization,a.detail_ref)=(r.organization,r.reference)
 LEFT JOIN agent_content_bodies b ON (b.organization,b.reference)=(r.organization,r.reference)
 WHERE a.id=pg_temp.id(99404)), 'the original audit points to the marker without the removed body');
COMMIT;
\echo Verified tenant batch rollback, recycled connection and independent audit after removal
