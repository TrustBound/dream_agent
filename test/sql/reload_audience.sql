BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT starter='lee' AND readers=ARRAY['sam','kim']
  FROM agent_load_run_audience('red',pg_temp.id(8110))),
  'completed child keeps the original recipients on reconnect');
UPDATE agent_runs SET agent_ref=pg_temp.id(79),definition_version='handoff',
    run_version=pg_temp.id(17101)
  WHERE organization='red' AND id=pg_temp.id(8120);
SELECT pg_temp.verify((SELECT starter='lee' AND readers=ARRAY['sam','kim']
  FROM agent_load_run_audience('red',pg_temp.id(8120))),
  'a change of speaker cannot drop a recipient');

-- The adapter resolves current memberships, including the starter. Keep
-- missing identities in the join so that revocation cannot shrink the test.
CREATE TEMP TABLE membership(person text PRIMARY KEY, roles text[]);
INSERT INTO membership VALUES ('lee',ARRAY['owner']),('sam',ARRAY['ops']),('kim',ARRAY['accounts']);
CREATE TEMP VIEW shared_receipt AS
  WITH audience AS (
    SELECT array_agg(ROW('red',m.person,m.roles,false)::agent_reader_columns) AS everyone
    FROM agent_load_run_audience('red',pg_temp.id(8120)) a
    CROSS JOIN LATERAL unnest(array_prepend(a.starter,a.readers)) AS recipient(person)
    LEFT JOIN membership m ON m.person=recipient.person
    HAVING bool_and(m.person IS NOT NULL)
  )
  SELECT 'received' AS body FROM audience
  WHERE agent_visible_to_readers(everyone,'red',NULL,false,ARRAY['owner','ops','accounts'],false);
SELECT pg_temp.verify((SELECT body='received' FROM shared_receipt),
  'three different current roles qualify for the same item');
DELETE FROM membership WHERE person='sam';
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM shared_receipt),
  'one revoked recipient closes the shared view');
ROLLBACK;
\echo Verified reader inheritance, separate roles, handoff and revocation after reconnect
