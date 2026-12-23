SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';

-- A pair of rows can otherwise satisfy both immediate-parent foreign
-- keys while never actually descending from the requested root.
SELECT pg_temp.reject($q$
  INSERT INTO agent_runs (
    id, session_id, organization, agent_name, agent_ref, definition_version, run_version,
    root_run_id, parent_run_id, agent_path, agent_refs, depth, status, started_by,
    started_by_roles, limits, mode, driver)
  SELECT pg_temp.id(child), pg_temp.id(1), 'red', 'child', pg_temp.id(70), 'v1', pg_temp.id(71),
    pg_temp.id(10), pg_temp.id(parent), 'child', ARRAY[pg_temp.id(70)], level_number,
    'running', 'lee', ARRAY['member'], '{}', 'explicit', 'manual'
  FROM (VALUES (501,502,1),(502,501,2)) AS cycle(child,parent,level_number)
$q$, '23503');

-- A grandchild in another session still shares the root's ownership record.
INSERT INTO agent_runs (
  id, session_id, organization, agent_name, agent_ref, definition_version, run_version,
  root_run_id, parent_run_id, agent_path, agent_refs, depth, status, started_by,
  started_by_roles, limits, mode, driver)
VALUES (pg_temp.id(503), pg_temp.id(2), 'red', 'child', pg_temp.id(72), 'v1', pg_temp.id(73),
  pg_temp.id(10), pg_temp.id(11), 'child', ARRAY[pg_temp.id(70)], 2, 'running',
  'lee', ARRAY['member'], '{}', 'explicit', 'manual');
SELECT pg_temp.verify((SELECT array_agg(r.depth ORDER BY r.depth) = ARRAY[0,1,2]
  FROM agent_runs r JOIN agent_run_trees t USING (organization,root_run_id)
  WHERE r.organization = 'red' AND t.root_run_id = pg_temp.id(10)
    AND t.owner = pg_temp.id(401) AND t.generation = 2), 'shared ownership across three levels');
SELECT pg_temp.verify((SELECT parent_depth = 1 AND session_id = pg_temp.id(2)
  FROM agent_runs WHERE organization = 'red' AND id = pg_temp.id(503)), 'cross-session child');
SELECT pg_temp.verify(run_id = pg_temp.id(503) AND session_id = pg_temp.id(2)
  AND sequence = 1, 'grandchild uses its own session and the shared tree lease')
FROM agent_start_step('red', pg_temp.id(503), pg_temp.id(401), 2,
  'notice', NULL, NULL, NULL, '{}');
SELECT pg_temp.reject($q$SELECT agent_start_step('red', pg_temp.id(503), pg_temp.id(400), 1,
  'notice', NULL, NULL, NULL, '{}')$q$, '55000');
SELECT pg_temp.reject($q$UPDATE agent_runs SET parent_run_id = pg_temp.id(503)
  WHERE organization = 'red' AND id = pg_temp.id(11)$q$, '23503');
SELECT pg_temp.reject($q$UPDATE agent_runs SET depth = 1
  WHERE organization = 'red' AND id = pg_temp.id(10)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_runs SET depth = 0
  WHERE organization = 'red' AND id = pg_temp.id(11)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_runs SET depth = 1
  WHERE organization = 'red' AND id = pg_temp.id(503)$q$, '23503');
SELECT pg_temp.reject($q$UPDATE agent_runs SET root_run_id = pg_temp.id(12)
  WHERE organization = 'red' AND id = pg_temp.id(503)$q$, '23503');
SELECT pg_temp.reject($q$UPDATE agent_runs SET parent_run_id = pg_temp.id(20), depth = 1
  WHERE organization = 'red' AND id = pg_temp.id(503)$q$, '23503');
SELECT pg_temp.reject($q$UPDATE agent_runs SET root_run_id = pg_temp.id(20)
  WHERE organization = 'red' AND id = pg_temp.id(503)$q$, '23503');
SELECT pg_temp.verify((SELECT parent_run_id = pg_temp.id(11) AND root_run_id = pg_temp.id(10)
  FROM agent_runs WHERE organization = 'red' AND id = pg_temp.id(503)), 'reject reparenting across trees');
ROLLBACK;

SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[5],
                      'ancestry schema version');
RESET ROLE;
\echo 'Verified exact parent depth, tenant membership and rejection of cyclic ancestry'
