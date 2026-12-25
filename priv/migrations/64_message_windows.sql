--- migration:up
-- Publication locks already serialize the tenant, topic and intentional key.
-- A sliding duplicate changes the anchor without changing the accepted event.
CREATE TYPE agent_window_mode AS ENUM ('fixed','sliding');
ALTER TABLE agent_publication_locks
  ADD COLUMN accepted_message uuid,
  ADD COLUMN latest_duplicate timestamptz,
  ADD FOREIGN KEY (organization,accepted_message) REFERENCES agent_topic_messages(organization,id);

CREATE FUNCTION agent_window_open(
  policy agent_window_mode, duration_ns numeric, accepted timestamptz,
  latest timestamptz, observed timestamptz
) RETURNS boolean LANGUAGE plpgsql IMMUTABLE AS $body$
DECLARE
  anchor timestamptz;
BEGIN
  IF policy IS NULL OR duration_ns IS NULL OR duration_ns <= 0
    OR duration_ns IN ('NaN'::numeric,'Infinity'::numeric)
    OR duration_ns <> trunc(duration_ns) THEN
    RAISE EXCEPTION 'Expected an explicit mode and positive duration in nanoseconds' USING ERRCODE='22023';
  END IF;
  IF accepted IS NULL THEN RETURN false; END IF;
  anchor := CASE WHEN policy='sliding' THEN greatest(accepted,latest) ELSE accepted END;
  RETURN extract(epoch FROM observed-anchor) * 1000000000 < duration_ns;
END
$body$;

-- Call after current publisher authority is checked in this transaction.
-- Preserve the ordered fan-out, session acceptance and wake-up transaction.
CREATE FUNCTION agent_publish_in_window(
  tenant text, channel text, identity_key text, policy agent_window_mode, duration_ns numeric,
  proposed uuid, codec text, subject_key text, payload uuid, publisher uuid, source_run uuid,
  targets agent_ordered_delivery[]
) RETURNS uuid LANGUAGE plpgsql VOLATILE SECURITY INVOKER AS $body$
DECLARE
  current_key agent_publication_locks;
  previous agent_topic_messages;
  observed timestamptz;
  saved uuid;
BEGIN
  PERFORM agent_lock_publication(tenant,channel,identity_key);
  SELECT * INTO STRICT current_key FROM agent_publication_locks
    WHERE organization=tenant AND topic=channel AND message_key=identity_key;
  -- Recover the latest accepted event on upgrade before the first new write.
  SELECT * INTO previous FROM agent_topic_messages
    WHERE organization=tenant AND topic=channel AND message_key=identity_key AND status='accepted'
      AND (current_key.accepted_message IS NULL OR id=current_key.accepted_message)
    ORDER BY published_at DESC,id DESC;
  observed := clock_timestamp();
  IF agent_window_open(policy,duration_ns,previous.published_at,current_key.latest_duplicate,observed) THEN
    IF policy='sliding' THEN
      UPDATE agent_publication_locks
        SET accepted_message=previous.id,latest_duplicate=greatest(latest_duplicate,observed)
        WHERE organization=tenant AND topic=channel AND message_key=identity_key;
    END IF;
    RETURN previous.id;
  END IF;
  saved := agent_save_ordered_publication(tenant,channel,identity_key,NULL,proposed,codec,
    subject_key,payload,publisher,source_run,targets);
  UPDATE agent_publication_locks SET accepted_message=saved,latest_duplicate=NULL
    WHERE organization=tenant AND topic=channel AND message_key=identity_key;
  RETURN saved;
END
$body$;

UPDATE agent_schema_version SET version=64;
--- migration:down
DROP FUNCTION agent_publish_in_window(text,text,text,agent_window_mode,numeric,uuid,text,text,uuid,uuid,uuid,agent_ordered_delivery[]);
DROP FUNCTION agent_window_open(agent_window_mode,numeric,timestamptz,timestamptz,timestamptz);
ALTER TABLE agent_publication_locks DROP COLUMN latest_duplicate, DROP COLUMN accepted_message;
DROP TYPE agent_window_mode;
UPDATE agent_schema_version SET version=63;
--- migration:end
