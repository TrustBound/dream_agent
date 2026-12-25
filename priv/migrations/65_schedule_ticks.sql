--- migration:up
-- The harness binds a stable schedule reference to its definition. The
-- occurrence is independent of any worker, duplicate window or candidate ID.
CREATE TABLE agent_schedule_ticks (
  organization text NOT NULL,
  schedule_ref uuid NOT NULL,
  planned_at timestamptz NOT NULL,
  topic text NOT NULL,
  codec_version text NOT NULL,
  timer_id uuid NOT NULL,
  fired_at timestamptz,
  message_id uuid,
  CHECK (message_id IS NULL OR fired_at IS NOT NULL),
  PRIMARY KEY (organization,schedule_ref,planned_at),
  UNIQUE (organization,message_id),
  UNIQUE (timer_id),
  FOREIGN KEY (organization,message_id) REFERENCES agent_topic_messages(organization,id)
);
CREATE INDEX agent_pending_ticks ON agent_schedule_ticks(organization,planned_at) WHERE fired_at IS NULL;
ALTER TABLE agent_schedule_ticks ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_schedule_ticks FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_schedule_ticks USING
  (organization = NULLIF(current_setting('dream_agent.organization',true),''));

-- A settled occurrence cannot be reopened or rebound to another tenant.
CREATE TRIGGER agent_preserve_tick_key
  BEFORE UPDATE OF organization,schedule_ref,planned_at,topic,codec_version,timer_id
  ON agent_schedule_ticks FOR EACH ROW EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_preserve_tick_result
  BEFORE UPDATE ON agent_schedule_ticks FOR EACH ROW WHEN (OLD.fired_at IS NOT NULL)
  EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_preserve_tick_history
  BEFORE DELETE OR TRUNCATE ON agent_schedule_ticks FOR EACH STATEMENT
  EXECUTE FUNCTION agent_preserve_fact();

-- Register once, even if two nodes restore the same planned occurrence.
CREATE FUNCTION agent_plan_tick(tenant text, schedule_id uuid, planned timestamptz,
  channel text, codec text, candidate uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  tick agent_schedule_ticks;
BEGIN
  INSERT INTO agent_schedule_ticks(organization,schedule_ref,planned_at,topic,codec_version,timer_id)
    VALUES(tenant,schedule_id,planned,channel,codec,candidate)
    ON CONFLICT (organization,schedule_ref,planned_at) DO NOTHING;
  IF FOUND THEN
    RETURN candidate;
  END IF;
  SELECT * INTO tick FROM agent_schedule_ticks WHERE organization=tenant
    AND schedule_ref=schedule_id AND planned_at=planned FOR UPDATE;
  IF NOT FOUND OR tick.topic IS DISTINCT FROM channel OR tick.codec_version IS DISTINCT FROM codec THEN
    RAISE EXCEPTION 'Schedule definition changed' USING ERRCODE='55000';
  END IF;
  RETURN tick.timer_id;
END
$body$;

-- The trusted adapter resolves and locks current authority for this tenant
-- inside the same transaction. An empty authorized set records a skipped tick.
CREATE FUNCTION agent_fire_tick(tenant text, schedule_id uuid, planned timestamptz,
  timer uuid, channel text, codec text, proposed uuid, subject_key text, payload uuid,
  targets agent_ordered_delivery[])
RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  tick agent_schedule_ticks;
  identity_key text;
  saved uuid;
BEGIN
  SELECT * INTO tick FROM agent_schedule_ticks WHERE organization=tenant
    AND schedule_ref=schedule_id AND planned_at=planned AND timer_id=timer
    AND topic=channel AND codec_version=codec FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Unknown schedule occurrence' USING ERRCODE='55000';
  END IF;
  IF planned > clock_timestamp() THEN
    RAISE EXCEPTION 'Schedule timer is not due' USING ERRCODE='55000';
  END IF;
  IF tick.fired_at IS NOT NULL THEN RETURN tick.message_id; END IF;
  IF targets IS NULL THEN
    RAISE EXCEPTION 'Missing authorized delivery plan' USING ERRCODE='23502';
  END IF;
  IF cardinality(targets)>0 THEN
    identity_key := jsonb_build_array(tenant,schedule_id,extract(epoch FROM planned))::text;
    PERFORM agent_lock_publication(tenant,channel,identity_key);
    saved := agent_save_ordered_publication(tenant,channel,identity_key,NULL,proposed,
      codec,subject_key,payload,timer,NULL,targets);
  END IF;
  UPDATE agent_schedule_ticks SET message_id=saved,fired_at=clock_timestamp()
    WHERE organization=tenant AND timer_id=timer;
  RETURN saved;
END
$body$;
UPDATE agent_schema_version SET version = 65;

--- migration:down
DROP FUNCTION agent_fire_tick(text,uuid,timestamptz,uuid,text,text,uuid,text,uuid,agent_ordered_delivery[]);
DROP FUNCTION agent_plan_tick(text,uuid,timestamptz,text,text,uuid);
DROP TABLE agent_schedule_ticks;
UPDATE agent_schema_version SET version = 64;
--- migration:end
