--- migration:up
-- Provision a gate explicitly when registering independent authority.
-- A new definition of the same agent must not reset the gate.
CREATE TABLE agent_sponsor_status (
  organization text NOT NULL,
  agent_ref uuid NOT NULL,
  status text NOT NULL CHECK (status IN ('enabled','suspended')),
  changed_by_event uuid REFERENCES agent_audit(id),
  PRIMARY KEY (organization,agent_ref)
);
ALTER TABLE agent_sponsor_status ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_sponsor_status FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_sponsor_status
  USING (organization = NULLIF(current_setting('dream_agent.organization',true),''));

-- Hold this lock through the entire start transaction, including admission.
CREATE FUNCTION agent_lock_sponsor_status(tenant text, agent_key uuid)
RETURNS text LANGUAGE plpgsql VOLATILE SECURITY INVOKER AS $body$
DECLARE
  current_status text;
BEGIN
  PERFORM agent_check_scope_role();
  SELECT status INTO current_status FROM agent_sponsor_status
    WHERE organization=tenant AND agent_ref=agent_key FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Independent start status unavailable' USING ERRCODE='42501';
  END IF;
  RETURN current_status;
END
$body$;

CREATE TYPE agent_sponsor_change AS (
  organization text, agent_ref uuid, definition_version text, person text, operation text
);
CREATE TYPE agent_sponsor_authority AS (
  checked_in xid8, authenticated_person text, checked_change agent_sponsor_change,
  verdict text, authority_ref uuid
);

-- The application locks the active registration and membership in this
-- transaction. Supply the exact verdict produced by the trusted writer.
CREATE FUNCTION agent_save_sponsor_change(
  requested agent_sponsor_change, basis agent_sponsor_authority, event_key uuid
) RETURNS text LANGUAGE plpgsql VOLATILE SECURITY INVOKER AS $body$
DECLARE
  tenant text := NULLIF(current_setting('dream_agent.organization',true),'');
  saved text;
BEGIN
  PERFORM agent_check_scope_role();
  IF tenant IS NULL OR tenant IS DISTINCT FROM requested.organization
    OR requested.person IS NULL OR requested.agent_ref IS NULL OR requested.definition_version IS NULL
    OR requested.operation IS NULL OR requested.operation NOT IN ('suspend','restore')
    OR basis.checked_in IS DISTINCT FROM pg_current_xact_id()
    OR basis.authenticated_person IS DISTINCT FROM requested.person
    OR basis.checked_change IS DISTINCT FROM requested
    OR basis.verdict IS NULL OR basis.verdict NOT IN ('allow','deny') OR basis.authority_ref IS NULL THEN
    RAISE EXCEPTION 'Sponsor decision unavailable' USING ERRCODE='42501';
  END IF;
  SELECT status INTO saved FROM agent_sponsor_status
    WHERE organization=tenant AND agent_ref=requested.agent_ref FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Independent start status unavailable' USING ERRCODE='42501';
  END IF;
  INSERT INTO agent_audit(organization,id,actor,agent_refs,event,target,outcome,detail_ref,at)
    VALUES(tenant,event_key,requested.person,ARRAY[]::uuid[],'sponsor.'||requested.operation,
      requested.agent_ref::text,CASE basis.verdict WHEN 'allow' THEN 'applied' ELSE 'denied' END,
      basis.authority_ref,clock_timestamp());
  IF basis.verdict='allow' THEN
    UPDATE agent_sponsor_status SET
      status=CASE requested.operation WHEN 'suspend' THEN 'suspended' ELSE 'enabled' END,
      changed_by_event=event_key
      WHERE organization=tenant AND agent_ref=requested.agent_ref RETURNING status INTO STRICT saved;
  END IF;
  RETURN saved;
END
$body$;

UPDATE agent_schema_version SET version=93;

--- migration:down
DROP FUNCTION agent_save_sponsor_change(agent_sponsor_change,agent_sponsor_authority,uuid);
DROP TYPE agent_sponsor_authority;
DROP TYPE agent_sponsor_change;
DROP FUNCTION agent_lock_sponsor_status(text,uuid);
DROP TABLE agent_sponsor_status;
UPDATE agent_schema_version SET version=92;
--- migration:end
