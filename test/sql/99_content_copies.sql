GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON agent_external_copies TO fixture_writer;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_content_bodies
 SELECT 'red',pg_temp.id(n),convert_to('private-'||n,'UTF8') FROM generate_series(99200,99208) n;
-- Mixed summary, provider state, index, embedding, diagnostic, queued copy
-- and cache. The second original stays readable even with a shared derivative.
INSERT INTO agent_content_sources VALUES
 ('red',pg_temp.id(99201),pg_temp.id(99200)),
 ('red',pg_temp.id(99201),pg_temp.id(99208)),
 ('red',pg_temp.id(99202),pg_temp.id(99201)),
 ('red',pg_temp.id(99203),pg_temp.id(99200)),
 ('red',pg_temp.id(99204),pg_temp.id(99203)),
 ('red',pg_temp.id(99205),pg_temp.id(99201)),
 ('red',pg_temp.id(99206),pg_temp.id(99205)),
 ('red',pg_temp.id(99207),pg_temp.id(99202)),
 ('red',pg_temp.id(99207),pg_temp.id(99204)),
 ('red',pg_temp.id(99202),pg_temp.id(99207));
INSERT INTO agent_external_copies VALUES
 ('red',pg_temp.id(99210),pg_temp.id(99202)),
 ('red',pg_temp.id(99211),pg_temp.id(99202)),
 ('red',pg_temp.id(99212),pg_temp.id(99208));
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_invalidated_copies(pg_temp.id(99200)))
 AND agent_content_available('red',pg_temp.id(99207)),'no invalidation before removal');
SAVEPOINT kept;
DELETE FROM agent_content_bodies WHERE reference=pg_temp.id(99200);
SELECT pg_temp.verify((SELECT count(DISTINCT content_ref)=8 AND count(*)=9
 AND bool_and(NOT agent_content_available('red',content_ref))
 AND array_agg(copy_ref ORDER BY copy_ref) FILTER(WHERE copy_ref IS NOT NULL)
  = ARRAY[pg_temp.id(99210),pg_temp.id(99211)]
 FROM agent_invalidated_copies(pg_temp.id(99200))),
 'locate affected originals and derivatives once per external handle across a cycle');
SELECT pg_temp.verify(agent_content_available('red',pg_temp.id(99208))
 AND (SELECT count(*)=3 FROM agent_external_copies),'independent source and external inventory survive');
ROLLBACK TO kept;
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_invalidated_copies(pg_temp.id(99200))),
 'rollback cannot imply removal');
SELECT agent_restore_removal(ROW('red',pg_temp.id(99200),now()));
SELECT pg_temp.verify((SELECT count(*)=9 FROM agent_invalidated_copies(pg_temp.id(99200))),
 'restore identifies the same pending external work');
SELECT pg_temp.reject('DELETE FROM agent_external_copies','23514');
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_invalidated_copies(pg_temp.id(99200)))
 AND NOT EXISTS(SELECT FROM agent_external_copies),'no cross-tenant copy discovery');
ROLLBACK;
