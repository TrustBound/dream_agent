GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON agent_fork_sources TO fixture_writer;
SET ROLE fixture_migrator;
SELECT pg_temp.verify((SELECT array_agg(version) FROM agent_schema_version) = ARRAY[6],
                      'history schema version');
SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT array_agg(history_position)
  FROM agent_load_history('red', pg_temp.id(1), ARRAY[pg_temp.id(11)])) = ARRAY[2,3]::bigint[],
  'read one run in journal order');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_load_history('red', pg_temp.id(1), '{}')),
                      'empty source permissions');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_load_history('red', pg_temp.id(1), NULL)),
                      'missing source permissions');
SELECT pg_temp.reject($q$SELECT agent_fork_session('red',pg_temp.id(1),2,pg_temp.id(600),
  'lee',ARRAY[pg_temp.id(10)])$q$, 'P0002');
SELECT pg_temp.reject($q$SELECT agent_fork_session('red',pg_temp.id(1),9,pg_temp.id(600),
  'lee',ARRAY[pg_temp.id(10),pg_temp.id(11)])$q$, 'P0002');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_sessions WHERE id = pg_temp.id(600)),
                      'inaccessible cut leaves no branch');
SELECT pg_temp.verify(agent_fork_session('red', pg_temp.id(1), 2, pg_temp.id(600), 'lee',
  ARRAY[pg_temp.id(10),pg_temp.id(11)]) = pg_temp.id(600), 'distinct fork session');
SELECT pg_temp.verify(agent_fork_session('red', pg_temp.id(1), 2, pg_temp.id(601), 'lee',
  ARRAY[pg_temp.id(11)]) = pg_temp.id(601), 'fork the permitted subset');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT forked_from = pg_temp.id(1) AND forked_at_sequence = 2
  AND input_order = 'shared' AND created_by = 'lee'
  FROM agent_sessions WHERE organization = 'red' AND id = pg_temp.id(600)), 'branch identity');
SELECT pg_temp.verify(NOT EXISTS (SELECT FROM agent_steps WHERE session_id = pg_temp.id(600)),
                      'no copied journal rows');
SELECT pg_temp.verify((SELECT array_agg(history_position)
  FROM agent_load_history('red',pg_temp.id(601),ARRAY[pg_temp.id(10),pg_temp.id(11)]))
  = ARRAY[2]::bigint[], 'later permission cannot expand the captured prefix');
SELECT pg_temp.verify((SELECT array_agg(history_position)
  FROM agent_load_history('red',pg_temp.id(600),ARRAY[pg_temp.id(11)]))
  = ARRAY[2]::bigint[], 'revoked source excluded on read');
SELECT pg_temp.reject($q$UPDATE agent_sessions SET forked_at_sequence = 4
  WHERE id = pg_temp.id(600)$q$, '23514');
SELECT pg_temp.reject($q$UPDATE agent_fork_sources SET source_sequence = 3$q$, '23514');
SELECT pg_temp.reject('DELETE FROM agent_fork_sources', '23514');
SELECT pg_temp.reject('TRUNCATE agent_fork_sources', '23514');

-- A completion committed after the fork is still a fact on its original run.
SELECT pg_temp.verify(state = 'finished', 'original step completed after fork')
FROM agent_finish_step('red',pg_temp.id(10),pg_temp.id(401),2,1,pg_temp.id(610),
  '{}','{}','{}','{}');
SELECT pg_temp.verify((SELECT state = 'started' AND result_ref IS NULL AND finished_at IS NULL
  FROM agent_load_history('red',pg_temp.id(600),ARRAY[pg_temp.id(10)]) WHERE history_position = 1),
  'no post-fork result in an inherited start');

-- Compare all source fields across the new branch commit.
SELECT jsonb_agg(to_jsonb(original) ORDER BY original.sequence) AS source_before_branch
FROM agent_steps AS original
WHERE original.organization = 'red' AND original.session_id = pg_temp.id(1)
\gset

-- Use a fresh run for new branch work. Its local sequence is independent
-- of the original session and the cut, and cannot shadow inherited items.
INSERT INTO agent_run_trees (organization, root_run_id, generation, owner, lease_until)
  VALUES ('red', pg_temp.id(602), 1, pg_temp.id(603), 'infinity');
INSERT INTO agent_runs (
  id, session_id, organization, agent_name, agent_ref, definition_version, run_version,
  root_run_id, parent_run_id, agent_path, agent_refs, depth, status, started_by,
  started_by_roles, limits, mode, driver)
VALUES (pg_temp.id(602), pg_temp.id(600), 'red', 'branch', pg_temp.id(72), 'v1', pg_temp.id(73),
  pg_temp.id(602), NULL, 'branch', '{}', 0, 'running',
  'lee', ARRAY['member'], '{}', 'explicit', 'manual');
SELECT pg_temp.verify(sequence = 1, 'branch sequence independent of source')
FROM agent_start_step('red',pg_temp.id(602),pg_temp.id(603),1,'user_message',NULL,NULL,
  pg_temp.id(604),'{}');
COMMIT;

BEGIN;
SET LOCAL dream_agent.organization = 'red';
SELECT pg_temp.verify((SELECT array_agg(source_run_id)
  FROM agent_load_history('red',pg_temp.id(600),ARRAY[pg_temp.id(10),pg_temp.id(11),pg_temp.id(602)]))
  = ARRAY[pg_temp.id(10),pg_temp.id(11),pg_temp.id(602)], 'branch excludes later original steps');
SELECT pg_temp.verify((SELECT array_agg(source_run_id)
  FROM agent_load_history('red',pg_temp.id(1),ARRAY[pg_temp.id(10),pg_temp.id(11),pg_temp.id(602)]))
  = ARRAY[pg_temp.id(10),pg_temp.id(11),pg_temp.id(11),pg_temp.id(10)], 'source untouched');
SELECT pg_temp.verify((
  SELECT jsonb_agg(to_jsonb(original) ORDER BY original.sequence)
  FROM agent_steps AS original
  WHERE original.organization = 'red' AND original.session_id = pg_temp.id(1)
) = :'source_before_branch'::jsonb, 'branch commit leaves every original step unchanged');
SELECT pg_temp.verify(agent_fork_session('red',pg_temp.id(600),3,pg_temp.id(605),'lee',
  ARRAY[pg_temp.id(10),pg_temp.id(11),pg_temp.id(602)]) = pg_temp.id(605), 'fork of a branch');
SELECT pg_temp.verify((SELECT source_session_id = pg_temp.id(600) AND source_sequence = 1
  AND history_position = 3 AND payload_ref = pg_temp.id(604)
  FROM agent_load_history('red',pg_temp.id(605),ARRAY[pg_temp.id(602)])),
  'nested branch retains immediate local origin');
SELECT pg_temp.verify((SELECT source_session_id = pg_temp.id(1) AND source_sequence = 2
  AND state = 'finished' AND result_ref = pg_temp.id(101) AND definition_version = 'v1'
  FROM agent_load_history('red',pg_temp.id(605),ARRAY[pg_temp.id(11)])),
  'nested branch retains the original effect identity');
SELECT pg_temp.verify((SELECT source_session_id = pg_temp.id(1) AND source_sequence = 1
  AND state = 'started' AND result_ref IS NULL
  FROM agent_load_history('red',pg_temp.id(605),ARRAY[pg_temp.id(10)])),
  'nested branch preserves the initial cut');
COMMIT;
RESET ROLE;
\echo 'Verified ordered scoped history, independent branches, frozen cuts and original source links'
