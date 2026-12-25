-- Application-owned access rows and private content are separate from
-- publication facts. The authenticated reader is bound by the trusted adapter.
SET ROLE fixture_writer;
SET dream_agent.organization='red';
CREATE FUNCTION pg_temp.events_for(person text, requested uuid)
RETURNS TABLE(id uuid, published_at timestamptz, body text)
LANGUAGE sql STABLE SECURITY INVOKER AS $$
  SELECT m.id,m.published_at,p.body FROM agent_topic_messages m
    JOIN fixture_topic_readers a ON (a.organization,a.message_id)=(m.organization,m.id)
    LEFT JOIN fixture_topic_payloads p ON (p.organization,p.reference)=(m.organization,m.data_ref)
    WHERE m.status='accepted' AND m.topic='orders' AND m.codec_version='v1'
      AND a.person=$1 AND (requested IS NULL OR m.id=requested)
    ORDER BY m.published_at,m.id
$$;
