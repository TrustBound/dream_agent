BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
-- Group and child receipts were committed by the migration 30 fixture.
CREATE FUNCTION pg_temp.sibling(verdict text, op text) RETURNS agent_sibling_stop LANGUAGE sql AS $$
  WITH change AS (SELECT ROW('red',pg_temp.id(19100),pg_temp.id(19104),op,
    pg_temp.id(62000))::agent_control_request AS request)
  SELECT ROW(request,ROW(pg_current_xact_id(),ROW('red','lee',NULL,'{}')::agent_respondent,
    request,verdict,pg_temp.id(62001))::agent_control_authority,
    pg_temp.id(62002),pg_temp.id(62003))::agent_sibling_stop FROM change
$$;
CREATE FUNCTION pg_temp.stop_group(owner_id integer, generation bigint, failed uuid[],
  stops agent_sibling_stop[], events agent_feed_fact[]) RETURNS agent_steps LANGUAGE sql AS $$
  SELECT agent_stop_required_group('red',pg_temp.id(19000),pg_temp.id(owner_id),generation,
    pg_temp.id(19002),'["research"]',failed,stops,pg_temp.id(62004),'{}',events,'{}')
$$;
SELECT pg_temp.reject($q$SELECT pg_temp.stop_group(401,2,ARRAY[pg_temp.id(19200)],
  ARRAY[pg_temp.sibling('allow','cancel')],'{}')$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.stop_group(403,3,'{}',
  ARRAY[pg_temp.sibling('allow','cancel')],'{}')$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.stop_group(403,3,ARRAY[pg_temp.id(19100)],
  ARRAY[pg_temp.sibling('allow','cancel')],'{}')$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.stop_group(403,3,ARRAY[pg_temp.id(19200)],'{}','{}')$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.stop_group(403,3,ARRAY[pg_temp.id(19200)],
  ARRAY[pg_temp.sibling('allow','cancel'),pg_temp.sibling('allow','cancel')],'{}')$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.stop_group(403,3,ARRAY[pg_temp.id(19200)],
  ARRAY[pg_temp.sibling('allow','resume')],'{}')$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.stop_group(403,3,ARRAY[pg_temp.id(19200)],
  ARRAY[pg_temp.sibling('deny','cancel')],'{}')$q$,'42501');
-- A missing feed fails after cancellation and before the transaction can commit.
SELECT pg_temp.reject($q$SELECT pg_temp.stop_group(403,3,ARRAY[pg_temp.id(19200)],
  ARRAY[pg_temp.sibling('allow','cancel')],
  ARRAY[ROW(pg_temp.id(62005),pg_temp.id(62006),'failed','public',NULL,NULL)::agent_feed_fact])$q$,'23503');
SELECT pg_temp.verify((SELECT status='waiting' AND run_version=pg_temp.id(19104)
    FROM agent_runs WHERE id=pg_temp.id(19100))
  AND NOT EXISTS(SELECT FROM agent_run_controls WHERE run_id=pg_temp.id(19100))
  AND (SELECT state='started' FROM agent_steps WHERE run_id=pg_temp.id(19000) AND sequence=1),
  'rollback leaves group and sibling intact');
SAVEPOINT last_result;
-- Simulate the remaining child finishing before the parent records its slot.
UPDATE agent_runs SET status='finished',finished_at=now(),run_version=pg_temp.id(62007)
  WHERE organization='red' AND id=pg_temp.id(19100);
SELECT pg_temp.reject($q$SELECT pg_temp.stop_group(403,3,ARRAY[pg_temp.id(19200)],'{}','{}')$q$,'55000');
SELECT FROM agent_finish_step('red',pg_temp.id(19000),pg_temp.id(403),3,2,pg_temp.id(62008),'{}','{}','{}','{}');
SELECT pg_temp.verify((SELECT state='finished'
  FROM pg_temp.stop_group(403,3,ARRAY[pg_temp.id(19200)],'{}','{}')),
  'a fully recorded group can close without active siblings');
ROLLBACK TO last_result;
SELECT pg_temp.verify((SELECT state='finished' AND result_ref=pg_temp.id(62004)
  FROM pg_temp.stop_group(403,3,ARRAY[pg_temp.id(19200)],
    ARRAY[pg_temp.sibling('allow','cancel')],'{}')), 'record group failure');
SELECT pg_temp.reject($q$SELECT agent_start_workflow_child('red',pg_temp.id(19000),pg_temp.id(403),3,
  pg_temp.id(19002),'["research"]','["research",2]',ROW(pg_temp.id(19300),pg_temp.id(19301),
    pg_temp.id(19302),pg_temp.id(72),'researcher','v2','shared',pg_temp.id(19303))::agent_helper_start)$q$,'55000');
SELECT pg_temp.reject($q$SELECT pg_temp.stop_group(403,3,ARRAY[pg_temp.id(19200)],
  ARRAY[pg_temp.sibling('allow','cancel')],'{}')$q$,'55000');
SELECT pg_temp.verify((SELECT outcome->>'status'='cancelled' AND run_version=pg_temp.id(62002)
    FROM agent_runs WHERE id=pg_temp.id(19100))
  AND (SELECT count(*)=1 FROM agent_run_controls WHERE run_id=pg_temp.id(19100))
  AND (SELECT run_version=pg_temp.id(19205) FROM agent_runs WHERE id=pg_temp.id(19200))
  AND NOT EXISTS(SELECT FROM agent_runs WHERE id=pg_temp.id(19300)),
  'preserve completed sibling and cancel once without late admission');
ROLLBACK;
\echo Verified required group closure, current authority, rollback and late admission
