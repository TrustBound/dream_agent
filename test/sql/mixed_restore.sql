SAVEPOINT restore_fixture;
-- Same permitted pair and real query as the retrieval fixture. Keep the
-- entire source set in the adapter so the database must enforce removal.
INSERT INTO agent_content_sources VALUES ('red',pg_temp.id(99004),pg_temp.id(99001));
INSERT INTO agent_external_copies VALUES ('red',pg_temp.id(99303),pg_temp.id(99004));
INSERT INTO agent_feeds VALUES ('red',pg_temp.id(99300),pg_temp.id(10));
INSERT INTO agent_feed_entries
 SELECT 'red',pg_temp.id(99300),n,pg_temp.id(99300+n),pg_temp.id(10),pg_temp.id(10),
        pg_temp.id(1),1,'section','public',pg_temp.id(ref),NULL,now()
 FROM (VALUES(1,99004),(2,99001)) AS items(n,ref);
CREATE TEMP TABLE expected_history AS SELECT ARRAY(
 SELECT s FROM agent_steps s WHERE run_id=pg_temp.id(10) ORDER BY sequence) AS steps;
CREATE FUNCTION pg_temp.restore_replay()
 RETURNS TABLE(placement bigint,ref uuid,body bytea) LANGUAGE plpgsql AS $body$
BEGIN
 RETURN QUERY EXECUTE $q$
 WITH resumed AS (
:resume
 )
 SELECT e.position,e.payload_ref,b.body
 FROM resumed e LEFT JOIN agent_content_bodies b ON b.organization='red'
   AND b.reference=e.payload_ref AND agent_content_available(b.organization,b.reference)
 WHERE e.cursor_matches ORDER BY e.position
 $q$ USING pg_temp.id(99300),NULL::uuid,NULL::bigint,'public'::text,
  ARRAY[pg_temp.id(99301),pg_temp.id(99302)];
END
$body$;
SAVEPOINT older_content;
DELETE FROM agent_content_bodies WHERE reference=pg_temp.id(99006);
SELECT pg_temp.verify((SELECT count(body)=1 FROM pg_temp.restore_replay()),'removal masks only the mixed entry');
ROLLBACK TO older_content;
SELECT pg_temp.verify((SELECT count(body)=2 FROM pg_temp.restore_replay()),'offline snapshot still contains both bodies');
SELECT agent_restore_removal(ROW('red',pg_temp.id(99006),now()));
SELECT agent_restore_removal(ROW('red',pg_temp.id(99006),now()));
SELECT agent_check_restored_history('red',pg_temp.id(10),steps) FROM expected_history;
SELECT pg_temp.verify((SELECT count(*)=2 AND count(body)=1
 AND bool_or(placement=1 AND ref=pg_temp.id(99004) AND body IS NULL)
 AND bool_or(placement=2 AND ref=pg_temp.id(99001) AND convert_from(body,'UTF8')='99001')
 FROM pg_temp.restore_replay()) AND EXISTS(SELECT FROM agent_invalidated_copies(pg_temp.id(99006))
 WHERE copy_ref=pg_temp.id(99303)), 'preserve timeline and external work after marker reconciliation');
DO $restore$
DECLARE
 pair agent_reader_columns[] := ARRAY[ROW('red','lee',ARRAY['sales'],false)::agent_reader_columns,
   ROW('red','pat',ARRAY['review'],false)::agent_reader_columns];
 allowed uuid[] := ARRAY(SELECT pg_temp.id(n) FROM generate_series(99001,99006) n);
 method text;
BEGIN
 FOREACH method IN ARRAY ARRAY['text','cosine','l2','inner_product'] LOOP
   PERFORM pg_temp.verify((SELECT array_agg(reference)=ARRAY[pg_temp.id(99001)]
    FROM pg_temp.search(method,pair,allowed)), 'restored source excluded from '||method);
 END LOOP;
END
$restore$;
ROLLBACK TO restore_fixture;
\echo Verified mixed-source restoration across the journal, authorized replay and retrieval
