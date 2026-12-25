--- migration:up
-- Persist the harness's source for every ordered delivery even if its
-- subject has not resolved to a session at publication time.
CREATE TABLE agent_delivery_sources (
  organization text NOT NULL,
  delivery_id uuid NOT NULL,
  source_ref uuid NOT NULL,
  PRIMARY KEY (organization,delivery_id),
  FOREIGN KEY (organization,delivery_id) REFERENCES agent_deliveries(organization,id)
);
ALTER TABLE agent_delivery_sources ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_delivery_sources FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_delivery_sources
  USING (organization=NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime'));
CREATE TRIGGER agent_keep_delivery_source BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_delivery_sources
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

CREATE FUNCTION agent_order_delivery(tenant text, session_key uuid, origin_ref uuid, delivery uuid)
RETURNS void LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  PERFORM FROM agent_sessions WHERE organization=tenant AND id=session_key FOR UPDATE;
  IF EXISTS (SELECT FROM agent_session_inputs WHERE organization=tenant AND session_id=session_key
             AND source_ref=origin_ref AND source_item=delivery) THEN
    RAISE EXCEPTION 'Delivery identity already belongs to an input' USING ERRCODE='unique_violation';
  END IF;
  PERFORM agent_accept_input(tenant,session_key,origin_ref,delivery);
END
$body$;

CREATE FUNCTION agent_order_bound_delivery() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  origin_ref uuid;
BEGIN
  SELECT source_ref INTO origin_ref FROM agent_delivery_sources
    WHERE organization=NEW.organization AND delivery_id=NEW.id;
  IF FOUND THEN
    PERFORM agent_order_delivery(NEW.organization,NEW.session_id,origin_ref,NEW.id);
  END IF;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_order_bound_delivery AFTER UPDATE OF session_id ON agent_deliveries
  FOR EACH ROW WHEN (OLD.session_id IS NULL AND NEW.session_id IS NOT NULL)
  EXECUTE FUNCTION agent_order_bound_delivery();

CREATE TYPE agent_ordered_delivery AS (
  delivery uuid, subscriber uuid, bound_session uuid, source_ref uuid
);
CREATE FUNCTION agent_save_ordered_publication(
  tenant text, channel text, identity_key text, prior uuid, proposed uuid,
  codec text, subject_key text, payload uuid, publisher uuid, source_run uuid,
  targets agent_ordered_delivery[]
) RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  plan agent_delivery_target[];
  target agent_ordered_delivery;
  saved uuid;
BEGIN
  IF targets IS NOT NULL AND prior IS NULL THEN
    plan := ARRAY(SELECT ROW(delivery,subscriber,bound_session)::agent_delivery_target
                  FROM unnest(targets));
  END IF;
  saved := agent_save_publication(tenant,channel,identity_key,prior,proposed,codec,
    subject_key,payload,publisher,source_run,plan);
  IF prior IS NOT NULL THEN RETURN saved; END IF;
  -- Lock sessions in a common order across overlapping fan-outs. Keep
  -- the supplied target order within a session.
  FOR target IN SELECT delivery,subscriber,bound_session,source_ref
      FROM unnest(targets) WITH ORDINALITY ORDER BY bound_session,ordinality LOOP
    INSERT INTO agent_delivery_sources VALUES(tenant,target.delivery,target.source_ref);
    IF target.bound_session IS NOT NULL THEN
      PERFORM agent_order_delivery(tenant,target.bound_session,target.source_ref,target.delivery);
    END IF;
  END LOOP;
  RETURN saved;
END
$body$;
UPDATE agent_schema_version SET version = 53;

--- migration:down
DROP FUNCTION agent_save_ordered_publication(text,text,text,uuid,uuid,text,text,uuid,uuid,uuid,agent_ordered_delivery[]);
DROP TYPE agent_ordered_delivery;
DROP TRIGGER agent_order_bound_delivery ON agent_deliveries;
DROP FUNCTION agent_order_bound_delivery();
DROP FUNCTION agent_order_delivery(text,uuid,uuid,uuid);
DROP TABLE agent_delivery_sources;
UPDATE agent_schema_version SET version = 52;

--- migration:end
