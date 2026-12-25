BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
SELECT pg_temp.verify((SELECT e.feed_id=pg_temp.id(340) AND e.position=1
  AND e.run_id=pg_temp.id(10) AND e.step_sequence=1 AND e.provenance_ref=pg_temp.id(343)
  AND e.event='draft_delta' AND e.visibility='diagnostic' AND r.removed_at IS NOT NULL
  AND b.body IS NULL AND s.derived_ref=pg_temp.id(68000)
  FROM agent_feed_entries e
  JOIN agent_content_records c ON (e.organization,e.payload_ref)=(c.organization,c.reference)
  JOIN agent_content_sources s ON (s.organization,s.source_ref)=(c.organization,c.reference)
  JOIN agent_content_removals r ON (r.organization,r.reference)=(c.organization,c.reference)
  LEFT JOIN agent_content_bodies b ON (b.organization,b.reference)=(c.organization,c.reference)
  WHERE e.event_id=pg_temp.id(341)), 'reconnect preserves the event, position and derivation link');
SELECT pg_temp.verify((SELECT m.id=pg_temp.id(2000) AND m.topic='incident'
  AND m.caused_by_run=pg_temp.id(10) AND b.reference IS NULL AND r.removed_at IS NOT NULL
  FROM agent_topic_messages m JOIN agent_content_sources s
    ON (m.organization,m.data_ref)=(s.organization,s.source_ref)
  JOIN agent_content_removals r ON (m.organization,m.data_ref)=(r.organization,r.reference)
  LEFT JOIN agent_content_bodies b ON (m.organization,m.data_ref)=(b.organization,b.reference)
  WHERE s.derived_ref=pg_temp.id(68000) AND m.id=pg_temp.id(2000)),
  'competing deletes preserve the original message, cause and second source edge');
SELECT pg_temp.reject($q$INSERT INTO agent_content_bodies VALUES
  ('red',pg_temp.id(342),'resurrected')$q$,'23505');
SELECT pg_temp.reject($q$DELETE FROM agent_content_removals$q$,'23514');
SELECT pg_temp.reject($q$DELETE FROM agent_content_sources$q$,'23514');
SELECT pg_temp.reject($q$UPDATE agent_content_records SET reference=pg_temp.id(68003)$q$,'23514');
SELECT pg_temp.verify((SELECT body='independent'::bytea FROM agent_content_bodies
  WHERE reference=pg_temp.id(68001)),'removal leaves independent content intact');
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('blue');
SELECT pg_temp.verify((SELECT body='different tenant'::bytea FROM agent_content_bodies
  WHERE reference=pg_temp.id(342)) AND NOT EXISTS(SELECT FROM agent_content_sources)
  AND NOT EXISTS(SELECT FROM agent_content_removals),'same reference has independent tenant history');
COMMIT;
\echo Verified content removal and scoped source links after reconnect
