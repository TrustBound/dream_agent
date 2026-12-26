GRANT SELECT,INSERT,DELETE ON agent_memory_entries TO fixture_writer;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('blue');
INSERT INTO agent_content_bodies VALUES ('blue',pg_temp.id(99007),'foreign');
INSERT INTO agent_memory_entries VALUES ('blue',pg_temp.id(99000),pg_temp.id(99007),
 'lee',true,'{}',false,'{}','policy','[1,0]',pg_temp.id(99009));
SELECT agent_use_organization('red');
INSERT INTO agent_content_bodies SELECT 'red',pg_temp.id(n),convert_to(n::text,'UTF8')
 FROM generate_series(99001,99006) n;
INSERT INTO agent_content_sources VALUES
 ('red',pg_temp.id(99004),pg_temp.id(99005)),
 ('red',pg_temp.id(99005),pg_temp.id(99006));
INSERT INTO agent_memory_entries
 SELECT 'red',pg_temp.id(99000),pg_temp.id(n),owner_id,false,roles,only_owner,
   jsonb_build_object('source',n),document,coords::vector,pg_temp.id(99009)
 FROM (VALUES
  (99001,'lee',ARRAY['sales','review'],false,'policy','[0,1]'),
  (99002,'lee',ARRAY['sales'],false,'policy policy','[1,0]'),
  (99003,NULL,'{}',true,'policy','[1,0]'),
  (99004,'lee',ARRAY['sales','review'],false,'policy','[1,0]')
 ) v(n,owner_id,roles,only_owner,document,coords);
-- Bind each reader separately. A hidden, higher-scoring row must never win.
CREATE FUNCTION pg_temp.search(mode text, readers agent_reader_columns[], sources uuid[])
 RETURNS TABLE(reference uuid,body bytea,origin jsonb,owner_id text,everyone boolean,
   permitted_roles text[],only_owner boolean,score double precision)
 LANGUAGE plpgsql AS $$
 BEGIN
   RETURN QUERY EXECUTE $query$
:query
$query$ USING pg_temp.id(99000), readers, sources, pg_temp.id(99009),
              mode,'simple'::regconfig,'policy','[1,0]'::vector;
 END
$$;
DO $test$
DECLARE
 sales agent_reader_columns := ('red','lee',ARRAY['sales'],false);
 review agent_reader_columns := ('red','pat',ARRAY['review'],false);
 foreign_reader agent_reader_columns := ('blue','pat',ARRAY['review'],false);
 allowed uuid[] := ARRAY(SELECT pg_temp.id(n) FROM generate_series(99001,99005) n);
 method text;
 trace jsonb;
 ranked integer;
BEGIN
 -- Use the packaged statement itself, with the same array and ranking parameters.
 EXECUTE $explain$EXPLAIN (ANALYZE, FORMAT JSON, TIMING OFF)
:query
$explain$ INTO trace USING pg_temp.id(99000), ARRAY[sales,review], allowed,
     pg_temp.id(99009),'l2','simple'::regconfig,'policy','[1,0]'::vector;
 SELECT sum((node->>'Actual Rows')::integer * (node->>'Actual Loops')::integer) INTO ranked
 FROM jsonb_path_query(trace,'strict $.** ? (@."Node Type" == "CTE Scan" && @."CTE Name" == "permitted")') node;
 PERFORM pg_temp.verify(ranked=1 AND (trace->0->'Plan'->>'Actual Rows')::integer=1,
   'only the one authorized row reached the ranking input in the captured plan');
 -- Reuse the connection and keep every candidate ID, including the other
 -- tenant's ID, in the source set. Source filtering cannot hide a scope bug.
 allowed := array_append(allowed,pg_temp.id(99007));
 FOREACH method IN ARRAY ARRAY['text','cosine','l2','inner_product'] LOOP
   PERFORM agent_use_organization('blue');
   PERFORM pg_temp.verify((SELECT count(*)=1 AND bool_and(
      reference=pg_temp.id(99007) AND convert_from(body,'UTF8')='foreign')
      FROM pg_temp.search(method,ARRAY[foreign_reader],allowed)),
      'blue sees only its own body for '||method);
   PERFORM pg_temp.verify(NOT EXISTS(SELECT FROM pg_temp.search(method,ARRAY[sales,review],allowed)),
      'red readers cannot search under blue scope for '||method);
   PERFORM agent_use_organization('red');
   PERFORM pg_temp.verify(NOT EXISTS(SELECT FROM pg_temp.search(method,ARRAY[foreign_reader],allowed)),
      'blue reader cannot search under red scope for '||method);
   PERFORM pg_temp.verify((SELECT count(*)=1 AND bool_and(reference=pg_temp.id(99001))
      FROM pg_temp.search(method,ARRAY[sales,review],allowed)),
      'red readers regain only their own result for '||method);
 END LOOP;
 -- A vector with the wrong dimensions would fail during distance evaluation.
 -- Insert it only on a row the current reader pair cannot see.
 INSERT INTO agent_content_bodies VALUES ('red',pg_temp.id(99008),'restricted');
 INSERT INTO agent_memory_entries VALUES ('red',pg_temp.id(99000),pg_temp.id(99008),
   'lee',false,ARRAY['sales'],false,'{}','policy','[1,0,0]',pg_temp.id(99009));
 allowed := array_append(allowed,pg_temp.id(99008));
 FOREACH method IN ARRAY ARRAY['text','cosine','l2','inner_product'] LOOP
   PERFORM pg_temp.verify((SELECT count(*)=1 AND bool_and(
     reference=pg_temp.id(99001) AND origin->>'source'='99001' AND owner_id='lee'
     AND permitted_roles=ARRAY['sales','review'] AND convert_from(body,'UTF8')='99001')
     FROM pg_temp.search(method,ARRAY[sales,review],allowed)), 'preserve permitted row for '||method);
 END LOOP;
 PERFORM pg_temp.verify(NOT EXISTS(SELECT FROM pg_temp.search('text',ARRAY[sales,foreign_reader],allowed))
  AND NOT EXISTS(SELECT FROM pg_temp.search('text',NULL,allowed))
  AND NOT EXISTS(SELECT FROM pg_temp.search('text',ARRAY[sales,NULL],allowed))
  AND NOT EXISTS(SELECT FROM pg_temp.search('text',ARRAY[sales,review],NULL)),
  'missing authorities and foreign readers fail closed');
 allowed := array_append(allowed,pg_temp.id(99006));
 PERFORM pg_temp.verify((SELECT array_agg(reference)=ARRAY[pg_temp.id(99004),pg_temp.id(99001)]
    FROM pg_temp.search('l2',ARRAY[sales,review],allowed)), 'return both visible rows in distance order');
 DELETE FROM agent_content_bodies WHERE reference IN (pg_temp.id(99006),pg_temp.id(99001));
 PERFORM pg_temp.verify(NOT EXISTS(SELECT FROM pg_temp.search('text',ARRAY[sales,review],allowed))
   AND NOT EXISTS(SELECT FROM agent_memory_entries WHERE reference=pg_temp.id(99001)),
   'removed body and removed transitive source cannot be retrieved');
END
$test$;
\echo Verified typed payloads, distinct roles and current sources before vector and text ranking
