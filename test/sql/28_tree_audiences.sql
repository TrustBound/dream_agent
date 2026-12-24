SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[28],
  'tree audience schema version');
SELECT pg_temp.verify(row_security_active('agent_tree_audiences'::regclass),
  'audience isolation is enforced on the table owner');
GRANT SELECT, INSERT ON agent_tree_audiences TO fixture_writer;
RESET ROLE;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_load_run_audience('red',pg_temp.id(8100))),
  'absence cannot become a starter-only grant');
SELECT pg_temp.reject($q$INSERT INTO agent_tree_audiences VALUES
  ('red',pg_temp.id(8100),ARRAY['sam',NULL])$q$,'23514');
INSERT INTO agent_tree_audiences VALUES
  ('red',pg_temp.id(8100),ARRAY['sam','kim']), ('red',pg_temp.id(8200),'{}');
SELECT pg_temp.reject($q$INSERT INTO agent_tree_audiences VALUES
  ('red',pg_temp.id(8100),ARRAY['other'])$q$,'23505');
SELECT pg_temp.reject($q$INSERT INTO agent_tree_audiences VALUES
  ('red',pg_temp.id(8110),ARRAY['sam'])$q$,'23503');
SELECT pg_temp.verify((SELECT starter='lee' AND readers=ARRAY['sam','kim']
  FROM agent_load_run_audience('red',pg_temp.id(8100))),
  'the lead retains the named audience');
SELECT pg_temp.verify((SELECT starter='lee' AND readers='{}'::text[]
  FROM agent_load_run_audience('red',pg_temp.id(8210))),
  'a separate tree with an explicitly empty list retains its starter');
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_tree_audiences)
  AND NOT EXISTS(SELECT FROM agent_load_run_audience('red',pg_temp.id(8110))),
  'another organization sees neither lead nor delegated audience');
SELECT pg_temp.reject($q$INSERT INTO agent_tree_audiences VALUES
  ('red',pg_temp.id(8100),ARRAY['kim'])$q$,'42501');
COMMIT;
