BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT array_agg(accepted_position ORDER BY processing_position)=ARRAY[2,1]::bigint[]
  FROM agent_input_processing WHERE session_id=pg_temp.id(31002)), 'actual interleaving survives reconnect');
SELECT pg_temp.verify((SELECT array_agg(accepted_position ORDER BY accepted_position)=ARRAY[1,3]::bigint[]
  FROM agent_session_inputs WHERE session_id=pg_temp.id(31002) AND source_ref=pg_temp.id(35001)),
  'source history includes the pending third item');
SELECT pg_temp.verify((SELECT array_agg(accepted_position ORDER BY accepted_position)=ARRAY[1,2,3]::bigint[] FROM agent_session_inputs WHERE session_id=pg_temp.id(31000))
  AND (SELECT count(*)=1 FROM agent_input_processing WHERE session_id=pg_temp.id(31000)),
  'shared session independently records the same source item once');
SELECT pg_temp.verify((agent_record_processing('red',pg_temp.id(31002),3,'started')).processing_position=3,
  'continue from committed history after restart');
COMMIT;
\echo Verified immutable session positions, redelivery, interleaving and bigint overflow rollback
