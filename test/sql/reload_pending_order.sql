-- check_combined_feed has restarted the server after the answer and handoff.
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
CREATE FUNCTION pg_temp.pending_inputs(session_key integer) RETURNS bigint[] LANGUAGE sql AS $$
  SELECT array_agg(i.accepted_position ORDER BY i.accepted_position)
  FROM agent_session_inputs i LEFT JOIN agent_input_processing p USING(organization,session_id,accepted_position)
  WHERE i.organization='red' AND i.session_id=pg_temp.id(session_key) AND p.processing_position IS NULL
$$;
SELECT pg_temp.verify(pg_temp.pending_inputs(9301)=ARRAY[1,2]::bigint[] AND EXISTS(
  SELECT FROM agent_runs r JOIN agent_wakeups w ON (r.organization,r.id)=(w.organization,w.target_id)
  WHERE r.id=pg_temp.id(9300) AND r.session_id=pg_temp.id(9301) AND r.run_version=pg_temp.id(9340)
    AND r.status='running' AND w.trigger_id=pg_temp.id(9339) AND w.disposition='consumed'),
  'the answer resumed its own waiting run without starting queued requests');
SELECT pg_temp.verify(pg_temp.pending_inputs(38001)=ARRAY[1,3]::bigint[] AND EXISTS(
  SELECT FROM agent_sessions WHERE id=pg_temp.id(38001) AND input_order='per_source'
    AND active_agent=pg_temp.id(38005)), 'handoff retained both pending inputs and the selected speaker');
SELECT pg_temp.verify(agent_process_ordered_input('red',pg_temp.id(38001),pg_temp.id(38010),
    pg_temp.id(38012),'started') IS NULL,'later message still waits for its source');
SELECT pg_temp.verify((agent_accept_input('red',pg_temp.id(38001),pg_temp.id(38010),
    pg_temp.id(38011))).accepted_position=1,'redelivery preserved acceptance');
SELECT pg_temp.verify(NOT (agent_process_ordered_input('red',pg_temp.id(38001),pg_temp.id(38010),
    pg_temp.id(38011),'started')).replayed,'process first pending message');
SELECT pg_temp.verify(NOT (agent_process_ordered_input('red',pg_temp.id(38001),pg_temp.id(38010),
    pg_temp.id(38012),'started')).replayed,'process the next message');
SELECT pg_temp.verify((SELECT array_agg(accepted_position ORDER BY processing_position)=ARRAY[2,1,3]::bigint[]
  FROM agent_input_processing WHERE session_id=pg_temp.id(38001)) AND pg_temp.pending_inputs(9301)=ARRAY[1,2]::bigint[],
  'processing is isolated between sessions');
ROLLBACK;
\echo Verified queued starts, resumed answer and handoff order after PostgreSQL restart
