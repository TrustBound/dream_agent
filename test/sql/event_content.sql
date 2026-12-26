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
-- Exercise a committed parent and child timeline after server restart.
CREATE FUNCTION pg_temp.resume_events(cursor_feed uuid, after_position bigint, channel text)
RETURNS TABLE(cursor_matches boolean,feed_id uuid,placement bigint,event_id uuid,
 run_id uuid,visibility text,payload_ref uuid,provenance_ref uuid)
LANGUAGE plpgsql SECURITY INVOKER AS $$
DECLARE permitted uuid[];
BEGIN
 SELECT array_agg(id) INTO permitted
 FROM unnest(ARRAY[pg_temp.id(341),pg_temp.id(344),pg_temp.id(408),pg_temp.id(411)]) id
 WHERE EXISTS (SELECT FROM fixture_event_access a WHERE a.person='reviewer'
  AND a.organization=current_setting('dream_agent.organization')
  AND a.feed=pg_temp.id(340) AND a.visibility=channel);
 RETURN QUERY EXECUTE $query$
:resume
$query$ USING pg_temp.id(340),cursor_feed,after_position,channel,permitted;
END
$$;
INSERT INTO fixture_event_access VALUES ('red','reviewer',pg_temp.id(340),'public');
SELECT pg_temp.verify((SELECT array_agg(placement ORDER BY placement)=ARRAY[1,4]::bigint[]
 AND array_agg(run_id ORDER BY placement)=ARRAY[pg_temp.id(10),pg_temp.id(11)]
 FROM pg_temp.resume_events(NULL,NULL,'diagnostic')), 'diagnostics preserve parent and child positions');
SELECT pg_temp.verify((SELECT array_agg(placement ORDER BY placement)=ARRAY[2,3]::bigint[]
 FROM pg_temp.resume_events(NULL,NULL,'public')), 'public replay excludes both diagnostics');
SELECT pg_temp.verify((SELECT count(*)=1 AND bool_and(cursor_matches AND placement=3 AND event_id=pg_temp.id(408))
 FROM pg_temp.resume_events(pg_temp.id(340),2,'public')), 'resume strictly after the committed position');
SELECT pg_temp.verify((SELECT NOT cursor_matches AND event_id IS NULL
 FROM pg_temp.resume_events(pg_temp.id(341),2,'public')), 'same position on a different feed is a mismatch');
SELECT pg_temp.verify((SELECT NOT cursor_matches AND event_id IS NULL
 FROM pg_temp.resume_events(NULL,2,'public')), 'a bare position has no feed identity');
DELETE FROM fixture_event_access WHERE visibility='diagnostic';
SELECT pg_temp.verify((SELECT cursor_matches AND event_id IS NULL
 FROM pg_temp.resume_events(pg_temp.id(340),1,'diagnostic')), 'revoked diagnostic authority suppresses the child');
SELECT pg_temp.verify((SELECT event_id=pg_temp.id(408)
 FROM pg_temp.resume_events(pg_temp.id(340),2,'public')), 'public authority remains independent');
\echo Verified scoped public and diagnostic feed replay after revocation
DELETE FROM fixture_event_access;
SELECT pg_temp.verify((SELECT count(*)=2 AND bool_and(result='denied' AND event_id IS NULL
  AND placement IS NULL AND body IS NULL) FROM unnest(ARRAY[341,68999]) n
  CROSS JOIN LATERAL pg_temp.read_projection('reviewer',pg_temp.id(n))),
  'revocation conceals both event existence and removal status');
ROLLBACK;
\echo Verified authorized event placement and indistinguishable denial for existing and absent entries
