GRANT SELECT,INSERT ON agent_delivery_sources TO fixture_writer;
GRANT SELECT ON agent_delivery_sources TO agent_runtime;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_sessions(organization,id,created_by,input_order) VALUES
  ('red',pg_temp.id(43000),'lee','shared'),('red',pg_temp.id(43001),'lee','per_source');
SELECT FROM agent_accept_input('red',pg_temp.id(43000),pg_temp.id(43002),pg_temp.id(43003));
CREATE FUNCTION pg_temp.publish(k text,n integer,plan agent_ordered_delivery[])
RETURNS uuid LANGUAGE sql AS $$
  SELECT agent_save_ordered_publication('red','orders',k,NULL,pg_temp.id(n),'v1',NULL,
    pg_temp.id(43004),pg_temp.id(43005),NULL,plan)
$$;
SELECT agent_lock_publication('red','orders','ordering');
SELECT pg_temp.reject($q$SELECT pg_temp.publish('ordering',43010,NULL)$q$,'23502');
SELECT pg_temp.reject($q$SELECT pg_temp.publish('ordering',43010,ARRAY[
  ROW(pg_temp.id(43011),pg_temp.id(43021),pg_temp.id(43000),pg_temp.id(43006))::agent_ordered_delivery,
  ROW(pg_temp.id(43012),pg_temp.id(43022),pg_temp.id(43001),NULL)::agent_ordered_delivery])$q$,'23502');
SELECT pg_temp.reject($q$SELECT pg_temp.publish('ordering',43010,ARRAY[
  ROW(pg_temp.id(43003),pg_temp.id(43021),pg_temp.id(43000),pg_temp.id(43002))::agent_ordered_delivery])$q$,'23505');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_topic_messages WHERE id=pg_temp.id(43010))
  AND NOT EXISTS(SELECT FROM agent_wakeups WHERE trigger_id=pg_temp.id(43010))
  AND NOT EXISTS(SELECT FROM agent_delivery_sources)
  AND NOT EXISTS(SELECT FROM agent_session_inputs WHERE session_id=pg_temp.id(43000) AND accepted_position>1),
  'rollback includes positions, sources and every target');
SELECT pg_temp.publish('ordering',43010,ARRAY[
  ROW(pg_temp.id(43012),pg_temp.id(43022),pg_temp.id(43000),pg_temp.id(43006))::agent_ordered_delivery,
  ROW(pg_temp.id(43011),pg_temp.id(43021),pg_temp.id(43000),pg_temp.id(43006))::agent_ordered_delivery,
  ROW(pg_temp.id(43013),pg_temp.id(43023),NULL,pg_temp.id(43007))::agent_ordered_delivery]);
SELECT pg_temp.verify((SELECT array_agg(source_item ORDER BY accepted_position)=
  ARRAY[pg_temp.id(43003),pg_temp.id(43012),pg_temp.id(43011)] FROM agent_session_inputs
  WHERE session_id=pg_temp.id(43000)) AND NOT EXISTS(SELECT FROM agent_session_inputs
  WHERE source_item=pg_temp.id(43013)),'bound targets follow prior chat in supplied order');
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT agent_lock_publication('red','orders','ordering');
SELECT pg_temp.verify(agent_save_ordered_publication('red','orders','ordering',pg_temp.id(43010),
  NULL,NULL,NULL,NULL,NULL,NULL,NULL)=pg_temp.id(43010),'authorized reuse needs no new targets');
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(NOT EXISTS(SELECT FROM agent_delivery_sources),'no foreign delivery sources');
COMMIT;
