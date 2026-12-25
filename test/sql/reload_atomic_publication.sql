BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify(
  (SELECT count(*)=1 AND bool_and(id=pg_temp.id(33001)) FROM agent_topic_messages
    WHERE organization='red' AND topic='orders' AND message_key='concurrent')
  AND (SELECT count(*)=1 AND bool_and(id=pg_temp.id(33002)) FROM agent_deliveries
    WHERE organization='red' AND message_id IN (pg_temp.id(33001),pg_temp.id(33011)))
  AND (SELECT count(*)=1 AND bool_and(source_ref=pg_temp.id(33003)) FROM agent_delivery_sources
    WHERE delivery_id IN (pg_temp.id(33002),pg_temp.id(33012)))
  AND (SELECT count(*)=1 AND bool_and(target_id=pg_temp.id(33002)) FROM agent_wakeups
    WHERE organization='red' AND trigger_id IN (pg_temp.id(33001),pg_temp.id(33011))),
  'one publication, delivery and wake after competing commits');
SELECT pg_temp.verify(
  NOT EXISTS(SELECT FROM agent_topic_messages WHERE id=pg_temp.id(33030))
  AND NOT EXISTS(SELECT FROM agent_deliveries WHERE message_id=pg_temp.id(33030))
  AND NOT EXISTS(SELECT FROM agent_wakeups WHERE trigger_id=pg_temp.id(33030)),
  'a delivery failure rolls back the complete publication');
COMMIT;
\echo Verified atomic publication, scoped reuse, competing transactions and delivery rollback
