BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
-- Read the expected source list independently of the current reader's view.
SELECT pg_temp.verify((SELECT count(*)=2 AND bool_and(f.source_finished)
  AND array_agg(s.kind ORDER BY f.history_position)=ARRAY['user_message','workflow_step']
  AND array_agg(s.payload_ref ORDER BY f.history_position)=ARRAY[pg_temp.id(5020),pg_temp.id(5021)]
  AND array_agg(s.result_ref ORDER BY f.history_position)=ARRAY[pg_temp.id(5022),pg_temp.id(5023)]
  AND bool_and(s.definition_version=j.definition_version AND s.workflow_key IS NOT DISTINCT FROM j.workflow_key)
  FROM agent_fork_sources f
  JOIN agent_load_source_facts('red',pg_temp.id(5027),ARRAY[pg_temp.id(4010)]) s
    ON (s.history_position,s.source_session_id,s.source_run_id,s.source_sequence)
     = (f.history_position,f.source_session_id,f.source_run_id,f.source_sequence)
  JOIN agent_steps j ON (j.organization,j.session_id,j.run_id,j.sequence)
     = (f.organization,f.source_session_id,f.source_run_id,f.source_sequence)
  WHERE f.fork_id=pg_temp.id(5027)), 'restore a checked typed input and the exact original stage under its version');
SELECT pg_temp.verify((SELECT count(*)=2 FROM agent_fork_sources WHERE fork_id=pg_temp.id(5027))
  AND NOT EXISTS(SELECT FROM agent_load_source_facts('red',pg_temp.id(5027),'{}')),
  'a revoked audience cannot replace the expected fork with an empty authorized projection');
SELECT pg_temp.verify((SELECT s.result_ref=pg_temp.id(101) AND h.result_ref=pg_temp.id(5001)
  AND h.call_id=s.call_id AND s.workflow_key='lookup' AND s.definition_version='v1'
  FROM agent_load_source_facts('red',pg_temp.id(5000),ARRAY[pg_temp.id(11)]) s
  JOIN agent_load_history('red',pg_temp.id(5000),ARRAY[pg_temp.id(11)]) h
    USING(history_position,source_session_id,source_run_id,source_sequence)),
  'recover the original effect independently of a replacement display value');
ROLLBACK;
\echo Verified reconnected fork links, original receipts and revoked sources
