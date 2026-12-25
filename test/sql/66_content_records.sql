GRANT SELECT,INSERT,UPDATE,DELETE,TRUNCATE ON agent_content_records,agent_content_bodies,
  agent_content_sources,agent_content_removals TO fixture_writer;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('blue');
INSERT INTO agent_content_bodies VALUES ('blue',pg_temp.id(342),'different tenant'),
  ('blue',pg_temp.id(68002),'foreign');
COMMIT;

BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
INSERT INTO agent_content_bodies VALUES ('red',pg_temp.id(342),'private draft'),
  ('red',pg_temp.id(68000),'summary'),('red',pg_temp.id(2001),'private incident'),('red',pg_temp.id(68001),'independent');
INSERT INTO agent_content_sources VALUES ('red',pg_temp.id(68000),pg_temp.id(342)),
  ('red',pg_temp.id(68000),pg_temp.id(2001));
SELECT pg_temp.reject($q$INSERT INTO agent_content_sources VALUES
  ('red',pg_temp.id(68000),pg_temp.id(68002))$q$,'23503');
SELECT pg_temp.reject($q$INSERT INTO agent_content_sources VALUES
  ('red',pg_temp.id(68002),pg_temp.id(342))$q$,'23503');
SELECT pg_temp.reject($q$INSERT INTO agent_content_removals VALUES
  ('red',pg_temp.id(342),clock_timestamp())$q$,'23514');
SELECT pg_temp.reject($q$UPDATE agent_content_bodies SET body='substituted' WHERE reference=pg_temp.id(342)$q$,'23514');
SELECT pg_temp.reject($q$TRUNCATE agent_content_bodies$q$,'23514');
SELECT pg_temp.verify((SELECT body='private draft'::bytea FROM agent_feed_entries e
  JOIN agent_content_bodies b ON (e.organization,e.payload_ref)=(b.organization,b.reference)
  WHERE e.event_id=pg_temp.id(341)),'before removal resolve only the scoped payload');
SAVEPOINT retained;
DELETE FROM agent_content_bodies WHERE reference=pg_temp.id(342);
ROLLBACK TO SAVEPOINT retained;
SELECT pg_temp.verify(EXISTS(SELECT FROM agent_content_bodies WHERE reference=pg_temp.id(342))
  AND NOT EXISTS(SELECT FROM agent_content_removals),'rollback restores the body without a false marker');
DELETE FROM agent_content_bodies WHERE reference=pg_temp.id(342);
COMMIT;
