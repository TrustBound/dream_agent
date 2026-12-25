--- migration:up
-- One serialization point per tenant, topic and message key. The transaction
-- must acquire it before consulting the applicable duplicate policy. A
-- conflicting snapshot fails rather than reading stale publication history.
CREATE TABLE agent_publication_locks (
  organization text NOT NULL,
  topic text NOT NULL,
  message_key text NOT NULL,
  holder xid8 NOT NULL,
  PRIMARY KEY (organization,topic,message_key)
);
ALTER TABLE agent_publication_locks ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_publication_locks FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_publication_locks
  USING (organization=NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime'));

CREATE FUNCTION agent_lock_publication(tenant text, channel text, identity_key text)
RETURNS void LANGUAGE sql VOLATILE SECURITY INVOKER AS $lock$
  INSERT INTO agent_publication_locks(organization,topic,message_key,holder)
    VALUES (tenant,channel,identity_key,pg_current_xact_id())
    ON CONFLICT (organization,topic,message_key) DO UPDATE SET holder=excluded.holder;
$lock$;

CREATE TYPE agent_delivery_target AS (delivery uuid, subscriber uuid, bound_session uuid);

-- The trusted publisher checks current authority and determines reuse after
-- acquiring the lock. Bind every delivery to this publication. Any failure
-- rolls back message, pending deliveries and wakes together.
CREATE FUNCTION agent_save_publication(
  tenant text, channel text, identity_key text, prior uuid, proposed uuid,
  codec text, subject_key text, payload uuid, publisher uuid, source_run uuid,
  targets agent_delivery_target[]
) RETURNS uuid LANGUAGE plpgsql VOLATILE SECURITY INVOKER AS $publish$
DECLARE
  accepted timestamptz;
  target agent_delivery_target;
BEGIN
  PERFORM FROM agent_publication_locks WHERE organization=tenant AND topic=channel
    AND message_key=identity_key AND holder=pg_current_xact_id() FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Publication lock required' USING ERRCODE='55000';
  END IF;
  IF prior IS NOT NULL THEN
    PERFORM FROM agent_topic_messages WHERE organization=tenant AND id=prior
      AND topic=channel AND message_key=identity_key AND status='accepted';
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Publication scope changed' USING ERRCODE='55000';
    END IF;
    RETURN prior;
  END IF;
  IF targets IS NULL THEN
    RAISE EXCEPTION 'Missing delivery plan' USING ERRCODE='23502';
  END IF;
  accepted := clock_timestamp();
  INSERT INTO agent_topic_messages
    (organization,id,topic,codec_version,message_key,subject,data_ref,publisher_ref,
      caused_by_run,status,published_at)
    VALUES (tenant,proposed,channel,codec,identity_key,subject_key,payload,publisher,
      source_run,'accepted',accepted);
  FOREACH target IN ARRAY targets LOOP
    INSERT INTO agent_deliveries
      (organization,id,message_id,agent_ref,subject,session_id,status,created_at)
      VALUES (tenant,target.delivery,proposed,target.subscriber,subject_key,
        target.bound_session,'pending',accepted);
    PERFORM agent_enqueue_wakeup(tenant,
      ROW(proposed,target.delivery,'topic_delivery')::agent_work_target,NULL,accepted);
  END LOOP;
  RETURN proposed;
END
$publish$;
UPDATE agent_schema_version SET version = 43;

--- migration:down
DROP FUNCTION agent_save_publication(text,text,text,uuid,uuid,text,text,uuid,uuid,uuid,agent_delivery_target[]);
DROP TYPE agent_delivery_target;
DROP FUNCTION agent_lock_publication(text,text,text);
DROP TABLE agent_publication_locks;
UPDATE agent_schema_version SET version = 42;

--- migration:end
