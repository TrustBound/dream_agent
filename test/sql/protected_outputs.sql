-- Reuse the owned blue tree from journal_scope.sql. This fixture supplies
-- the harness-owned content store. The package owns the step and feed.
SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'blue';
CREATE TEMP TABLE fixture_bodies(id uuid PRIMARY KEY, body jsonb NOT NULL);
INSERT INTO agent_feeds (organization, id, root_run_id)
  VALUES ('blue', pg_temp.id(7200), pg_temp.id(20));
SELECT sequence AS passed_step FROM agent_start_step(
  'blue',pg_temp.id(20),pg_temp.id(401),2,'notice',NULL,NULL,NULL,'{}') \gset
SELECT sequence AS failed_step FROM agent_start_step(
  'blue',pg_temp.id(20),pg_temp.id(401),2,'notice',NULL,NULL,NULL,'{}') \gset
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'blue';
INSERT INTO fixture_bodies VALUES
  (pg_temp.id(7201), :'passed'::jsonb),
  (pg_temp.id(7202), :'failed'::jsonb);
SELECT pg_temp.verify(state='finished','commit protected success')
  FROM agent_finish_step('blue',pg_temp.id(20),pg_temp.id(401),2,:passed_step,
    pg_temp.id(7201),'{}','{}',ARRAY[ROW(pg_temp.id(7200),pg_temp.id(7203),
      'checked','public',pg_temp.id(7201),pg_temp.id(7205))::agent_feed_fact],'{}');
SELECT pg_temp.verify(state='finished','commit protected failure')
  FROM agent_finish_step('blue',pg_temp.id(20),pg_temp.id(401),2,:failed_step,
    pg_temp.id(7202),'{}','{}',ARRAY[ROW(pg_temp.id(7200),pg_temp.id(7204),
      'checked','public',pg_temp.id(7202),pg_temp.id(7206))::agent_feed_fact],'{}');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'blue';
SELECT pg_temp.verify((
  SELECT array_agg(b.body ORDER BY e.position) = ARRAY[
    '{"status":"done [secret]","detail":"caller [secret] [secret] [secret]","adjacent":"preserved"}'::jsonb,
    '{"status":"Recording does not match the request","detail":"caller [secret] [secret] [secret]","adjacent":"preserved"}'::jsonb]
  FROM agent_feed_entries e
    JOIN agent_steps s ON e.organization=s.organization AND e.session_id=s.session_id
      AND e.step_sequence=s.sequence AND e.run_id=s.run_id
    JOIN fixture_bodies b ON b.id=s.result_ref AND b.id=e.payload_ref
  WHERE e.organization='blue' AND e.feed_id=pg_temp.id(7200) AND e.visibility='public'
    AND s.state='finished'
), 'committed protected fields and unchanged neighbors on both paths');
COMMIT;
RESET ROLE;
\echo 'Verified protected success and failure payloads through the journal and public feed'
