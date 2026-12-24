-- The application binds one complete array to one statement. Keep the
-- organization and resource conditions in that statement for every caller.
BEGIN;
SET LOCAL ROLE fixture_writer;
SET LOCAL dream_agent.organization='red';
CREATE TEMPORARY TABLE items (
  id integer PRIMARY KEY, organization text, collection text, owner_id text,
  everyone boolean, roles text[], only_owner boolean, score integer, changed boolean
);
INSERT INTO items VALUES
  (1,'red','notes','lee',false,ARRAY['support','finance'],false,11,false),
  (2,'red','notes','kim',false,ARRAY['finance'],false,99,false),
  (3,'red','notes','kim',true,'{}',false,21,false),
  (4,'blue','notes','lee',true,'{}',false,70,false),
  (5,'red','notes','lee',false,'{}',true,90,false),
  (6,'red','notes','lee',NULL,NULL,NULL,93,false),
  (7,'red','notes','lee',false,ARRAY['finance'],false,98,false),
  (8,'red','other','lee',true,'{}',false,84,false),
  (9,'red','notes',NULL,false,'{}',true,95,false);

CREATE FUNCTION pg_temp.matches(readers agent_reader_columns[]) RETURNS integer[]
LANGUAGE sql STABLE AS $body$
  SELECT array_agg(id ORDER BY score DESC)
  FROM items
  WHERE organization=current_setting('dream_agent.organization') AND collection='notes'
    AND agent_visible_to_readers(readers,organization,owner_id,everyone,roles,only_owner)
$body$;
DO $test$
DECLARE
  support agent_reader_columns := ('red','lee',ARRAY['support'],false);
  finance agent_reader_columns := ('red','kim',ARRAY['finance'],false);
  restricted agent_reader_columns := ('red','lee',ARRAY['support'],true);
  service agent_reader_columns := ('red',NULL,'{}'::text[],false);
  foreign_reader agent_reader_columns := ('blue','lee',ARRAY['support'],false);
  changed_ids integer[];
BEGIN
  PERFORM pg_temp.verify(pg_temp.matches(ARRAY[support])=ARRAY[5,3,1],
    'full access still requires the row audience');
  PERFORM pg_temp.verify(pg_temp.matches(ARRAY[restricted])=ARRAY[5,1],
    'ownership alone cannot admit an item outside the audience');
  PERFORM pg_temp.verify(pg_temp.matches(ARRAY[support,finance])=ARRAY[3,1],
    'two different qualifying roles retain a shared result before ranking');
  PERFORM pg_temp.verify(pg_temp.matches(ARRAY[service])=ARRAY[3],
    'an independent agent has no personal owner or sponsor roles');
  PERFORM pg_temp.verify(pg_temp.matches(ARRAY[support,foreign_reader]) IS NULL,
    'another tenant never matches a shared request');
  PERFORM pg_temp.verify(pg_temp.matches(ARRAY[support,NULL]) IS NULL,
    'one missing reader prevents the whole match');
  PERFORM pg_temp.verify(pg_temp.matches('{}') IS NULL AND pg_temp.matches(NULL) IS NULL,
    'an absent or empty predicate never permits a row');
  WITH updated AS (
    UPDATE items SET changed=true
    WHERE organization=current_setting('dream_agent.organization') AND collection='notes'
      AND agent_visible_to_readers(ARRAY[restricted,finance],organization,owner_id,everyone,roles,only_owner)
    RETURNING id
  )
  SELECT array_agg(id) INTO changed_ids FROM updated;
  PERFORM pg_temp.verify(changed_ids=ARRAY[1],
    'the bulk change applies the accountable owner and every reader condition together');
END
$test$;
ROLLBACK;
\echo Verified scoped lists, ranking and bulk writes under independent reader predicates
