--- migration:up
-- Typed completion identity is separate from the named topic namespace.
CREATE TABLE agent_completion_topics (
  organization text NOT NULL,
  run_id uuid NOT NULL,
  event_id uuid NOT NULL,
  PRIMARY KEY (organization,run_id),
  UNIQUE (organization,event_id),
  FOREIGN KEY (organization,run_id) REFERENCES agent_runs(organization,id),
  FOREIGN KEY (organization,event_id) REFERENCES agent_feed_entries(organization,event_id),
  FOREIGN KEY (organization,event_id) REFERENCES agent_topic_messages(organization,id)
);
ALTER TABLE agent_completion_topics ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_completion_topics FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_completion_topics
  USING (organization=NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime'));
CREATE TRIGGER agent_keep_completion_topic BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_completion_topics
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

CREATE FUNCTION agent_complete_with_topic(
  terminal agent_batch_finish, expected_version uuid, next_version uuid,
  feed_key uuid, event_key uuid, provenance uuid, targets agent_ordered_delivery[],
  checked_in xid8, authority uuid, allowed boolean
) RETURNS agent_runs LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  completed agent_runs;
BEGIN
  IF checked_in IS DISTINCT FROM pg_current_xact_id() OR authority IS NULL OR allowed IS NOT TRUE THEN
    RAISE EXCEPTION 'Missing current completion authority' USING ERRCODE='42501';
  END IF;
  IF terminal.result_ref IS NULL OR provenance IS NULL OR terminal.events IS NULL THEN
    RAISE EXCEPTION 'Missing checked result or provenance' USING ERRCODE='23502';
  END IF;
  -- Only the protected publication carries the result reference. The feed
  -- records the transition even when message admission refuses the fan-out.
  terminal.events := array_append(terminal.events,
    ROW(feed_key,event_key,'run_finished','diagnostic',NULL,provenance)::agent_feed_fact);
  completed := agent_complete_run(terminal,expected_version,next_version);
  PERFORM agent_lock_publication(completed.organization,completed.agent_ref::text,completed.id::text);
  PERFORM agent_save_ordered_publication(completed.organization,completed.agent_ref::text,
    completed.id::text,NULL,event_key,completed.definition_version,NULL,terminal.result_ref,
    completed.agent_ref,completed.id,targets);
  INSERT INTO agent_completion_topics VALUES(completed.organization,completed.id,event_key);
  PERFORM agent_require_delivery_owner(completed,terminal.worker,terminal.generation);
  RETURN completed;
END
$body$;
CREATE OR REPLACE FUNCTION agent_publish_in_window(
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
  IF source_run IS NOT NULL THEN
    PERFORM FROM agent_run_trees t JOIN agent_runs r USING(organization,root_run_id)
      WHERE t.organization=tenant AND r.id=source_run FOR UPDATE OF t;
  END IF;
  PERFORM agent_lock_publication(tenant,channel,identity_key);
  SELECT * INTO STRICT current_key FROM agent_publication_locks
    WHERE organization=tenant AND topic=channel AND message_key=identity_key;
  IF EXISTS (SELECT FROM agent_message_refusals f JOIN agent_topic_messages m
      ON m.organization=f.organization AND m.id=f.message_id
      WHERE f.organization=tenant AND f.message_id=proposed AND m.caused_by_run=source_run
        AND NOT EXISTS (SELECT FROM agent_completion_topics c WHERE c.organization=tenant AND c.event_id=m.id)
        AND m.topic=channel AND m.message_key=identity_key AND m.codec_version=codec
        AND m.subject IS NOT DISTINCT FROM subject_key AND m.data_ref=payload AND m.publisher_ref=publisher) THEN
    RETURN NULL;
  END IF;
  -- Recover the latest accepted event on upgrade before the first new write.
  SELECT * INTO previous FROM agent_topic_messages
    WHERE organization=tenant AND topic=channel AND message_key=identity_key AND status='accepted'
      AND NOT EXISTS (SELECT FROM agent_completion_topics c
        WHERE c.organization=tenant AND c.event_id=agent_topic_messages.id)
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
  IF saved IS NULL THEN RETURN NULL; END IF;
  UPDATE agent_publication_locks SET accepted_message=saved,latest_duplicate=NULL
    WHERE organization=tenant AND topic=channel AND message_key=identity_key;
  RETURN saved;
END
$body$;
UPDATE agent_schema_version SET version = 84;

--- migration:down
CREATE OR REPLACE FUNCTION agent_publish_in_window(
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
  IF source_run IS NOT NULL THEN
    PERFORM FROM agent_run_trees t JOIN agent_runs r USING(organization,root_run_id)
      WHERE t.organization=tenant AND r.id=source_run FOR UPDATE OF t;
  END IF;
  PERFORM agent_lock_publication(tenant,channel,identity_key);
  SELECT * INTO STRICT current_key FROM agent_publication_locks
    WHERE organization=tenant AND topic=channel AND message_key=identity_key;
  IF EXISTS (SELECT FROM agent_message_refusals f JOIN agent_topic_messages m
      ON m.organization=f.organization AND m.id=f.message_id
      WHERE f.organization=tenant AND f.message_id=proposed AND m.caused_by_run=source_run
        AND m.topic=channel AND m.message_key=identity_key AND m.codec_version=codec
        AND m.subject IS NOT DISTINCT FROM subject_key AND m.data_ref=payload AND m.publisher_ref=publisher) THEN
    RETURN NULL;
  END IF;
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
  IF saved IS NULL THEN RETURN NULL; END IF;
  UPDATE agent_publication_locks SET accepted_message=saved,latest_duplicate=NULL
    WHERE organization=tenant AND topic=channel AND message_key=identity_key;
  RETURN saved;
END
$body$;
DROP FUNCTION agent_complete_with_topic(agent_batch_finish,uuid,uuid,uuid,uuid,uuid,agent_ordered_delivery[],xid8,uuid,boolean);
DROP TABLE agent_completion_topics;
UPDATE agent_schema_version SET version = 83;

--- migration:end
