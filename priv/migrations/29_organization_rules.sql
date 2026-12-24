--- migration:up
-- The guard also protects an empty set against a concurrent first save.
CREATE TABLE agent_rule_sets (
  organization text PRIMARY KEY,
  revision uuid
);

CREATE TABLE agent_organization_rules (
  organization text NOT NULL REFERENCES agent_rule_sets,
  rule_id uuid NOT NULL,
  catalog_id uuid NOT NULL,
  body text NOT NULL,
  PRIMARY KEY (organization,rule_id)
);

ALTER TABLE agent_rule_sets ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_rule_sets FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_rule_sets
  USING (organization = NULLIF(current_setting('dream_agent.organization',true),''));

ALTER TABLE agent_organization_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_organization_rules FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_organization_rules
  USING (organization = NULLIF(current_setting('dream_agent.organization',true),''));

CREATE TYPE agent_rule_snapshot AS (organization text, checked_in xid8, revision uuid);
CREATE TYPE agent_rule_change AS (action text, rule_id uuid, catalog_id uuid, body text);

-- Set the authenticated tenant first. Take the lock before reading current
-- rules and hold through the protected operation and its audit write.
CREATE FUNCTION agent_lock_rules(editing boolean) RETURNS agent_rule_snapshot
LANGUAGE plpgsql VOLATILE SECURITY INVOKER AS $body$
DECLARE
  tenant text := NULLIF(current_setting('dream_agent.organization',true),'');
  previous uuid;
BEGIN
  PERFORM agent_check_scope_role();
  IF tenant IS NULL OR editing IS NULL THEN
    RAISE EXCEPTION 'Rule scope unavailable' USING ERRCODE='42501';
  END IF;
  INSERT INTO agent_rule_sets(organization) VALUES(tenant) ON CONFLICT DO NOTHING;
  IF editing THEN
    SELECT revision INTO STRICT previous FROM agent_rule_sets WHERE organization=tenant FOR UPDATE;
  ELSE
    SELECT revision INTO STRICT previous FROM agent_rule_sets WHERE organization=tenant FOR SHARE;
  END IF;
  RETURN ROW(tenant,pg_current_xact_id(),previous);
END
$body$;

CREATE FUNCTION agent_load_rules(snapshot agent_rule_snapshot)
RETURNS SETOF agent_organization_rules
LANGUAGE plpgsql VOLATILE SECURITY INVOKER AS $body$
BEGIN
  IF snapshot IS DISTINCT FROM agent_lock_rules(false) THEN
    RAISE EXCEPTION 'Rule snapshot changed' USING ERRCODE='40001';
  END IF;
  RETURN QUERY SELECT * FROM agent_organization_rules
    WHERE organization=snapshot.organization ORDER BY rule_id;
END
$body$;

-- Only the trusted adapter constructs this value from ChangeRules in the
-- current transaction. Keep the actor, edit, verdict and authority evidence
-- together. A stored snapshot or client request cannot supply this proof.
CREATE TYPE agent_rule_authority AS (
  snapshot agent_rule_snapshot, caller agent_respondent, proposed agent_rule_change,
  verdict text, authority_ref uuid
);

CREATE FUNCTION agent_apply_rule(
  change agent_rule_change, basis agent_rule_authority, event_key uuid
) RETURNS void LANGUAGE plpgsql VOLATILE SECURITY INVOKER AS $body$
DECLARE
  tenant text := NULLIF(current_setting('dream_agent.organization',true),'');
  caller agent_respondent := basis.caller;
BEGIN
  IF tenant IS NULL OR caller.organization IS DISTINCT FROM tenant
     OR caller.submitter IS NULL OR caller.agent_refs IS NULL
     OR array_position(caller.agent_refs,NULL) IS NOT NULL
     OR basis.authority_ref IS NULL OR basis.verdict IS DISTINCT FROM 'allow'
     OR basis.proposed IS DISTINCT FROM change THEN
    RAISE EXCEPTION 'ChangeRules authority unavailable' USING ERRCODE='42501';
  END IF;
  IF basis.snapshot IS DISTINCT FROM agent_lock_rules(true) THEN
    RAISE EXCEPTION 'Rule snapshot changed' USING ERRCODE='40001';
  END IF;
  IF change.action='save' THEN
    INSERT INTO agent_organization_rules VALUES(tenant,change.rule_id,change.catalog_id,change.body)
      ON CONFLICT (organization,rule_id) DO UPDATE
        SET catalog_id=excluded.catalog_id,body=excluded.body;
  ELSIF change.action='delete' AND change.catalog_id IS NULL AND change.body IS NULL THEN
    DELETE FROM agent_organization_rules WHERE organization=tenant AND rule_id=change.rule_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Rule unavailable' USING ERRCODE='P0002';
    END IF;
  ELSE
    RAISE EXCEPTION 'Invalid rule change' USING ERRCODE='22023';
  END IF;
  INSERT INTO agent_audit(organization,id,actor,authority_agent_ref,agent_refs,event,target,outcome,detail_ref)
    VALUES(tenant,event_key,caller.submitter,caller.authority_agent_ref,caller.agent_refs,
      'rule.'||change.action,change.rule_id::text,'applied',basis.authority_ref);
  UPDATE agent_rule_sets SET revision=event_key WHERE organization=tenant;
END
$body$;

UPDATE agent_schema_version SET version = 29;

--- migration:down
DROP FUNCTION agent_apply_rule(agent_rule_change,agent_rule_authority,uuid);
DROP TYPE agent_rule_authority;
DROP FUNCTION agent_load_rules(agent_rule_snapshot);
DROP FUNCTION agent_lock_rules(boolean);
DROP TYPE agent_rule_change,agent_rule_snapshot;
DROP TABLE agent_organization_rules,agent_rule_sets;
UPDATE agent_schema_version SET version = 28;

--- migration:end
