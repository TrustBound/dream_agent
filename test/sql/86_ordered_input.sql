BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by,input_order)
  VALUES('red',pg_temp.id(86000),'lee','shared'),('red',pg_temp.id(86001),'lee','per_source');
CREATE TEMP TABLE original_feed AS SELECT count(*) AS entries FROM agent_feed_entries;
SELECT agent_accept_input('red',pg_temp.id(n),pg_temp.id(86010),pg_temp.id(86020))
  FROM unnest(ARRAY[86000,86001]) n;
SELECT agent_accept_input('red',pg_temp.id(n),pg_temp.id(86011),pg_temp.id(86020))
  FROM unnest(ARRAY[86000,86001]) n;
SELECT agent_accept_input('red',pg_temp.id(n),pg_temp.id(86010),pg_temp.id(86021))
  FROM unnest(ARRAY[86000,86001]) n;
CREATE FUNCTION pg_temp.select_input(session_key integer, origin integer, item integer)
RETURNS agent_input_selection LANGUAGE sql AS $$
  SELECT agent_process_ordered_input('red',pg_temp.id(session_key),pg_temp.id(origin),pg_temp.id(item),'started')
$$;
SELECT pg_temp.verify(pg_temp.select_input(86000,86011,86020) IS NULL,'second source waits in shared order');
SELECT pg_temp.verify(pg_temp.select_input(86001,86010,86021) IS NULL,'later item waits within its source');
SAVEPOINT selection;
SELECT pg_temp.verify(NOT (pg_temp.select_input(86001,86011,86020)).replayed,'new processing receipt');
ROLLBACK TO selection;
SELECT pg_temp.verify(NOT (pg_temp.select_input(86001,86011,86020)).replayed,'rollback frees the receipt');
SELECT pg_temp.verify((pg_temp.select_input(86001,86011,86020)).replayed,'replay does not authorize another start');
SELECT pg_temp.verify((agent_accept_input('red',pg_temp.id(86001),pg_temp.id(86011),pg_temp.id(86020))).accepted_position=2,
  'original acceptance survives redelivery');
SELECT pg_temp.reject($q$SELECT agent_process_ordered_input('red',pg_temp.id(86001),pg_temp.id(86011),
  pg_temp.id(86020),'skipped')$q$,'55000');
SELECT pg_temp.select_input(86000,86010,86020);
SELECT pg_temp.select_input(86000,86011,86020);
SELECT pg_temp.select_input(86000,86010,86021);
SELECT pg_temp.select_input(86001,86010,86020);
SELECT pg_temp.select_input(86001,86010,86021);
SELECT pg_temp.verify((SELECT array_agg(accepted_position ORDER BY processing_position)=ARRAY[1,2,3]::bigint[]
  FROM agent_input_processing WHERE session_id=pg_temp.id(86000)) AND
  (SELECT array_agg(accepted_position ORDER BY processing_position)=ARRAY[2,1,3]::bigint[]
  FROM agent_input_processing WHERE session_id=pg_temp.id(86001))
  AND (SELECT count(*) FROM agent_feed_entries)=(SELECT entries FROM original_feed),
  'separate inbound order, interleaving and unchanged outbound timeline');
SET LOCAL dream_agent.organization='blue';
SELECT pg_temp.reject('SELECT pg_temp.select_input(86000,86010,86020)','P0002');
ROLLBACK;
