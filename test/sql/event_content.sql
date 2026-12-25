-- The application resolves current visibility before distinguishing an
-- absent row from a removed body. Never infer a removal from a failed join.
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
CREATE TEMP TABLE fixture_event_access (
  organization text, person text, feed uuid, visibility text,
  PRIMARY KEY(organization,person,feed,visibility)
);
INSERT INTO fixture_event_access VALUES ('red','reviewer',pg_temp.id(340),'diagnostic');
CREATE FUNCTION pg_temp.read_projection(person_id text, requested uuid)
RETURNS TABLE(result text, event_id uuid, placement bigint, body bytea)
LANGUAGE sql STABLE SECURITY INVOKER AS $body$
  SELECT CASE WHEN a.person IS NULL THEN 'denied'
              WHEN e.event_id IS NULL THEN 'absent'
              WHEN m.reference IS NOT NULL THEN 'removed'
              WHEN b.reference IS NOT NULL THEN 'available'
              ELSE 'unresolved' END,
         e.event_id,e.position,b.body
  FROM (VALUES ('red',person_id,pg_temp.id(340),'diagnostic')) q(organization,person,feed,visibility)
  LEFT JOIN fixture_event_access a USING(organization,person,feed,visibility)
  LEFT JOIN agent_feed_entries e ON (e.organization,e.feed_id,e.visibility)=(a.organization,a.feed,a.visibility)
    AND e.event_id=requested
  LEFT JOIN agent_content_removals m ON (e.organization,e.payload_ref)=(m.organization,m.reference)
  LEFT JOIN agent_content_bodies b ON (e.organization,e.payload_ref)=(b.organization,b.reference)
    AND m.reference IS NULL
$body$;
SELECT pg_temp.verify((SELECT result='removed' AND event_id=pg_temp.id(341) AND placement=1 AND body IS NULL
  FROM pg_temp.read_projection('reviewer',pg_temp.id(341))), 'a permitted event retains its exact position');
SELECT pg_temp.verify((SELECT result='absent' AND event_id IS NULL AND placement IS NULL AND body IS NULL
  FROM pg_temp.read_projection('reviewer',pg_temp.id(68999))), 'an authorized miss differs from removal');
DELETE FROM fixture_event_access;
SELECT pg_temp.verify((SELECT count(*)=2 AND bool_and(result='denied' AND event_id IS NULL
  AND placement IS NULL AND body IS NULL) FROM unnest(ARRAY[341,68999]) n
  CROSS JOIN LATERAL pg_temp.read_projection('reviewer',pg_temp.id(n))),
  'revocation conceals both event existence and removal status');
ROLLBACK;
\echo Verified authorized event placement and indistinguishable denial for existing and absent entries
