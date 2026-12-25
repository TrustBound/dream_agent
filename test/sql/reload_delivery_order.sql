BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(source_ref=pg_temp.id(43007) AND
  source_item=pg_temp.id(43013) AND accepted_position=1) FROM agent_session_inputs WHERE
  session_id=pg_temp.id(43001)) AND (SELECT count(*)=3 FROM agent_delivery_sources s
    JOIN agent_deliveries d ON (s.organization,s.delivery_id)=(d.organization,d.id)
    WHERE d.message_id=pg_temp.id(43010))
  AND (SELECT count(*)=3 FROM agent_session_inputs WHERE session_id=pg_temp.id(43000))
  AND (SELECT count(*)=3 FROM agent_wakeups WHERE trigger_id=pg_temp.id(43010)),
  'a competing late binding records one position and reuse adds no work');
COMMIT;
\echo Verified ordered publication, rollback, concurrent binding and source isolation
