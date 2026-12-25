--- migration:up
-- The trusted dispatcher checks current subscription and access through
-- commit. Derive subscriber and subject from the locked delivery.
CREATE FUNCTION agent_resolve_delivery_session(
  tenant text, delivery_key uuid, candidate uuid, creator text, ordering text,
  checked_in xid8, authority uuid, allowed boolean
) RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  item agent_deliveries;
  chosen uuid;
BEGIN
  IF checked_in IS DISTINCT FROM pg_current_xact_id() OR authority IS NULL OR allowed IS NOT TRUE THEN
    RAISE EXCEPTION 'Missing current mapping authority' USING ERRCODE='42501';
  END IF;
  SELECT d.* INTO STRICT item FROM agent_deliveries d JOIN agent_delivery_sources s
    ON (s.organization,s.delivery_id)=(d.organization,d.id)
    WHERE d.organization=tenant AND d.id=delivery_key AND d.status IN ('pending','started')
    FOR UPDATE OF d;
  IF item.session_id IS NOT NULL THEN RETURN item.session_id; END IF;
  IF item.subject IS NOT NULL THEN
    SELECT session_id INTO chosen FROM agent_subject_sessions
      WHERE organization=tenant AND agent_ref=item.agent_ref AND subject=item.subject;
  END IF;
  IF chosen IS NULL THEN
    BEGIN
      INSERT INTO agent_sessions(organization,id,created_by,input_order,active_agent)
        VALUES(tenant,candidate,creator,coalesce(ordering,'shared'),item.agent_ref);
      chosen := candidate;
      IF item.subject IS NOT NULL THEN
        INSERT INTO agent_subject_sessions(organization,agent_ref,subject,session_id)
          VALUES(tenant,item.agent_ref,item.subject,candidate)
          ON CONFLICT (organization,agent_ref,subject) DO NOTHING;
        IF NOT FOUND THEN
          -- Discard only the provisional session when a peer won this subject.
          RAISE EXCEPTION 'Concurrent subject assignment' USING ERRCODE='DA001';
        END IF;
      END IF;
    EXCEPTION WHEN SQLSTATE 'DA001' THEN
      SELECT session_id INTO STRICT chosen FROM agent_subject_sessions
        WHERE organization=tenant AND agent_ref=item.agent_ref AND subject=item.subject;
    END;
  END IF;
  -- The composite foreign key checks the mapping and locks its key when binding.
  -- Migration 53 accepts the original source exactly once upon binding.
  UPDATE agent_deliveries SET session_id=chosen WHERE organization=tenant AND id=delivery_key;
  RETURN chosen;
END
$body$;
UPDATE agent_schema_version SET version = 82;

--- migration:down
DROP FUNCTION agent_resolve_delivery_session(text,uuid,uuid,text,text,xid8,uuid,boolean);
UPDATE agent_schema_version SET version = 81;

--- migration:end
