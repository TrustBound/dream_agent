--- migration:up
-- The authenticated owner supplies consent for one agent. A grant never
-- conveys a role or the result of a particular operation's permission check.
CREATE TABLE agent_stand_in_grants (
  organization text NOT NULL,
  grant_id text NOT NULL,
  owner_id text NOT NULL,
  agent_ref uuid NOT NULL,
  issued_at timestamptz NOT NULL,
  expires_at timestamptz NOT NULL,
  issued_event uuid NOT NULL REFERENCES agent_audit(id),
  withdrawn_at timestamptz,
  withdrawn_event uuid REFERENCES agent_audit(id),
  PRIMARY KEY (organization,grant_id),
  CHECK ((withdrawn_at IS NULL) = (withdrawn_event IS NULL))
);

ALTER TABLE agent_stand_in_grants ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_stand_in_grants FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_stand_in_grants
  USING (organization = NULLIF(current_setting('dream_agent.organization',true),''));

CREATE TYPE agent_stand_in_key AS (
  organization text, grant_id text, owner_id text, agent_ref uuid
);
CREATE TYPE agent_stand_in_change AS (
  operation text, subject agent_stand_in_key, expires_at timestamptz
);
-- The trusted adapter binds authenticated consent, the current registration
-- and the policy decision to this precise change in the writing transaction.
CREATE TYPE agent_stand_in_authority AS (
  checked_in xid8, owner_id text, approved agent_stand_in_change,
  verdict text, authority_ref uuid
);

CREATE FUNCTION agent_apply_stand_in(
  change agent_stand_in_change, basis agent_stand_in_authority, event_key uuid
) RETURNS agent_stand_in_grants LANGUAGE plpgsql VOLATILE SECURITY INVOKER AS $body$
DECLARE
  tenant text := NULLIF(current_setting('dream_agent.organization',true),'');
  target agent_stand_in_key := change.subject;
  saved agent_stand_in_grants;
  occurred timestamptz;
BEGIN
  PERFORM agent_check_scope_role();
  IF tenant IS NULL OR target.organization IS DISTINCT FROM tenant
     OR target.owner_id IS NULL OR target.grant_id IS NULL OR target.agent_ref IS NULL
     OR basis.owner_id IS DISTINCT FROM target.owner_id
     OR basis.checked_in IS DISTINCT FROM pg_current_xact_id()
     OR basis.verdict IS DISTINCT FROM 'allow' OR basis.authority_ref IS NULL
     OR basis.approved IS DISTINCT FROM change THEN
    RAISE EXCEPTION 'Stand-in authority unavailable' USING ERRCODE='42501';
  END IF;

  IF change.operation='withdraw' AND change.expires_at IS NULL THEN
    SELECT * INTO saved FROM agent_stand_in_grants
      WHERE organization=tenant AND grant_id=target.grant_id
        AND owner_id=target.owner_id AND agent_ref=target.agent_ref
        AND withdrawn_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Stand-in unavailable' USING ERRCODE='42501';
    END IF;
  ELSIF change.operation IS DISTINCT FROM 'grant' OR change.expires_at IS NULL THEN
    RAISE EXCEPTION 'Invalid stand-in change' USING ERRCODE='22023';
  END IF;

  occurred := clock_timestamp();
  INSERT INTO agent_audit(organization,id,actor,agent_refs,event,target,outcome,detail_ref,at)
    VALUES(tenant,event_key,target.owner_id,ARRAY[]::uuid[],'stand_in.'||change.operation,
      target.grant_id,'applied',basis.authority_ref,occurred);

  IF change.operation='grant' THEN
    INSERT INTO agent_stand_in_grants(
      organization,grant_id,owner_id,agent_ref,issued_at,expires_at,issued_event
    ) VALUES(
      tenant,target.grant_id,target.owner_id,target.agent_ref,occurred,change.expires_at,event_key
    ) RETURNING * INTO STRICT saved;
  ELSE
    UPDATE agent_stand_in_grants SET withdrawn_at=occurred,withdrawn_event=event_key
      WHERE organization=tenant AND grant_id=target.grant_id RETURNING * INTO STRICT saved;
  END IF;
  RETURN saved;
END
$body$;

-- Hold the grant lock through the managed operation. Re-read current
-- permissions in the same transaction. Never use a cached grant as authority.
CREATE FUNCTION agent_require_stand_in(target agent_stand_in_key)
RETURNS agent_stand_in_grants LANGUAGE plpgsql VOLATILE SECURITY INVOKER AS $body$
DECLARE
  saved agent_stand_in_grants;
BEGIN
  PERFORM agent_check_scope_role();
  SELECT * INTO saved FROM agent_stand_in_grants
    WHERE organization=target.organization AND grant_id=target.grant_id
      AND owner_id=target.owner_id AND agent_ref=target.agent_ref FOR SHARE;
  IF NOT FOUND OR saved.withdrawn_at IS NOT NULL OR saved.expires_at <= clock_timestamp() THEN
    RAISE EXCEPTION 'Stand-in unavailable' USING ERRCODE='42501';
  END IF;
  RETURN saved;
END
$body$;

UPDATE agent_schema_version SET version = 39;

--- migration:down
DROP FUNCTION agent_require_stand_in(agent_stand_in_key);
DROP FUNCTION agent_apply_stand_in(agent_stand_in_change,agent_stand_in_authority,uuid);
DROP TYPE agent_stand_in_authority,agent_stand_in_change,agent_stand_in_key;
DROP TABLE agent_stand_in_grants;
UPDATE agent_schema_version SET version = 38;

--- migration:end
