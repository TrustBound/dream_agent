SET ROLE fixture_writer;
BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify((SELECT cause='report' AND target_id=pg_temp.id(8300)
    AND w.root_run_id=pg_temp.id(8300) AND accepted_at=s.finished_at
  FROM agent_ready_wakeups() w JOIN agent_steps s
    ON (w.organization,w.target_id)=(s.organization,s.run_id)
  WHERE w.trigger_id=pg_temp.id(8320) AND s.kind='agent_report' AND s.state='finished'),
  'a new connection can discover the committed report and wake together');
SELECT pg_temp.verify((SELECT array_agg(child) FROM agent_pending_helpers('red',pg_temp.id(8300)) child)
  = ARRAY[pg_temp.id(8310)],'a waiting parent can rebuild the outstanding child identity');
CREATE FUNCTION pg_temp.consume_report() RETURNS agent_steps LANGUAGE sql AS $$
  SELECT agent_take_helper_report('red',pg_temp.id(8300),pg_temp.id(401),3,
    pg_temp.id(8303),pg_temp.id(8304),pg_temp.id(8320))
$$;
COMMIT;
BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify((pg_temp.consume_report()).payload_ref=pg_temp.id(8314),'read the original report');
ROLLBACK;
BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify((SELECT status='waiting' AND run_version=pg_temp.id(8303)
    FROM agent_runs WHERE id=pg_temp.id(8300))
  AND EXISTS(SELECT FROM agent_ready_wakeups() WHERE trigger_id=pg_temp.id(8320)),
  'a rolled back consumption leaves the parent parked and the report discoverable');
SELECT pg_temp.verify((pg_temp.consume_report()).payload_ref=pg_temp.id(8314),'the current owner consumes it');
COMMIT;
BEGIN;
SET LOCAL dream_agent.organization='red';
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_pending_helpers('red',pg_temp.id(8300))),
  'a consumed report leaves the pending set');
SELECT pg_temp.verify(pg_temp.consume_report() IS NULL,'a duplicate signal cannot advance the parent twice');
SELECT pg_temp.verify((SELECT disposition='consumed' AND claimed_generation=3
    FROM agent_wakeups WHERE trigger_id=pg_temp.id(8320))
  AND (SELECT status='running' AND run_version=pg_temp.id(8304) FROM agent_runs WHERE id=pg_temp.id(8300))
  AND (SELECT count(*)=1 FROM agent_steps WHERE run_id=pg_temp.id(8300) AND kind='agent_report'),
  'one committed parent transition consumes the original report under the new claim');
COMMIT;
\echo 'Verified one parent transition after a missed notification, takeover and aborted consumption'
