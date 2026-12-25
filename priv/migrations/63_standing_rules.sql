--- migration:up
-- A standing grant is a separate consequence of an accepted tool approval.
-- Use the immutable answer event as its ID. Retain a reference to the
-- authorized argument pattern, never argument text or an inferred wildcard.
CREATE TYPE agent_rule_scope AS ENUM ('run','session','organization');
CREATE TYPE agent_rule_request AS (
  scope agent_rule_scope, tool_ref uuid, pattern_ref uuid
);
CREATE TYPE agent_standing_authority AS (
  checked_in xid8, answer agent_answer_authority, requested agent_rule_request,
  authority_ref uuid, verdict text
);
CREATE TABLE agent_standing_rules (
  organization text NOT NULL,
  id uuid NOT NULL REFERENCES agent_decision_records(id),
  decision_id uuid NOT NULL,
  run_id uuid NOT NULL,
  session_id uuid NOT NULL,
  scope agent_rule_scope NOT NULL,
  tool_ref uuid NOT NULL,
  pattern_ref uuid NOT NULL,
  granted_by text NOT NULL,
  authority_ref uuid NOT NULL,
  granted_at timestamptz NOT NULL,
  PRIMARY KEY (organization,id),
  FOREIGN KEY (organization,decision_id,run_id) REFERENCES agent_decisions(organization,id,run_id),
  FOREIGN KEY (organization,session_id) REFERENCES agent_sessions(organization,id)
);
CREATE INDEX agent_rule_candidates ON agent_standing_rules(organization,tool_ref);
CREATE TABLE agent_rule_revocations (
  organization text NOT NULL, rule_id uuid NOT NULL, event_key uuid NOT NULL REFERENCES agent_audit(id),
  PRIMARY KEY (organization,rule_id),
  FOREIGN KEY (organization,rule_id) REFERENCES agent_standing_rules
);

-- Delete only the live marker on revocation. A concurrent reader must
-- lock this row, including under repeatable read snapshots.
CREATE TABLE agent_active_rules (
  organization text NOT NULL, rule_id uuid NOT NULL,
  PRIMARY KEY (organization,rule_id),
  FOREIGN KEY (organization,rule_id) REFERENCES agent_standing_rules
);
ALTER TABLE agent_active_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_active_rules FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_active_rules
  USING (organization = NULLIF(current_setting('dream_agent.organization',true),''))
  WITH CHECK (organization = NULLIF(current_setting('dream_agent.organization',true),''));

ALTER TABLE agent_standing_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_standing_rules FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_standing_rules
  USING (organization = NULLIF(current_setting('dream_agent.organization',true),''))
  WITH CHECK (organization = NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_standing_rules_preserve BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_standing_rules
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

ALTER TABLE agent_rule_revocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_rule_revocations FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_rule_revocations
  USING (organization = NULLIF(current_setting('dream_agent.organization',true),''))
  WITH CHECK (organization = NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_rule_revocations_preserve BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_rule_revocations
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- Only the trusted adapter can resolve the stable tool and pattern from
-- the reviewed revision and verify authority for the selected scope.
-- For one-time approval use agent_save_answer without a grant.
CREATE FUNCTION agent_save_standing_approval(
  caller agent_respondent, submitted agent_reviewed_answer, basis agent_answer_authority,
  event_key uuid, feed_key uuid, requested agent_rule_request, proof agent_standing_authority
) RETURNS agent_decision_records LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  pending agent_decisions;
  fact agent_decision_records;
BEGIN
  pending := agent_lock_decision(caller.organization,submitted.decision_id);
  IF pending.kind IS DISTINCT FROM 'approval' OR submitted.disposition IS DISTINCT FROM 'approved'
     OR requested.scope IS NULL OR requested.tool_ref IS NULL OR requested.pattern_ref IS NULL
     OR proof.checked_in IS DISTINCT FROM pg_current_xact_id()
     OR proof.requested IS DISTINCT FROM requested OR proof.answer IS DISTINCT FROM basis
     OR proof.authority_ref IS NULL OR proof.verdict IS DISTINCT FROM 'allow' THEN
    -- Record a refused answer without closing the decision or waking the run.
    basis.verdict := 'deny';
  END IF;
  fact := agent_save_answer(caller,submitted,basis,event_key,feed_key);
  IF fact.refusal IS NOT NULL THEN RETURN fact; END IF;
  INSERT INTO agent_standing_rules(organization,id,decision_id,run_id,session_id,scope,
      tool_ref,pattern_ref,granted_by,authority_ref,granted_at)
    SELECT pending.organization,fact.id,pending.id,pending.run_id,r.session_id,requested.scope,
      requested.tool_ref,requested.pattern_ref,fact.actor,proof.authority_ref,fact.at
    FROM agent_runs r WHERE r.organization=pending.organization AND r.id=pending.run_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rule origin unavailable' USING ERRCODE='55000'; END IF;
  INSERT INTO agent_active_rules VALUES(pending.organization,fact.id);
  RETURN fact;
END
$body$;

-- Lock the grant through the protected transaction. This is only a candidate.
-- Check current denial, grantor authority, the pattern against effective
-- arguments and the action revision under lock before applying any action.
CREATE FUNCTION agent_standing_candidate(tenant text, grant_key uuid, member uuid, tool uuid)
RETURNS agent_standing_rules LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  saved agent_standing_rules;
BEGIN
  SELECT s.* INTO saved FROM agent_standing_rules s
    JOIN agent_active_rules a ON a.organization=s.organization AND a.rule_id=s.id
    JOIN agent_runs r ON r.organization=s.organization AND r.id=member
    WHERE s.organization=tenant AND s.id=grant_key AND s.tool_ref=tool
      AND (s.scope='organization' OR (s.scope='session' AND s.session_id=r.session_id)
        OR (s.scope='run' AND s.run_id=r.id)) FOR SHARE OF a;
  IF NOT FOUND OR EXISTS(SELECT FROM agent_rule_revocations
      WHERE organization=tenant AND rule_id=grant_key) THEN RETURN NULL; END IF;
  RETURN saved;
END
$body$;

CREATE TYPE agent_rule_revocation_authority AS (
  checked_in xid8, respondent agent_respondent, rule_id uuid, authority_ref uuid, verdict text
);
CREATE FUNCTION agent_revoke_rule(
  caller agent_respondent, grant_key uuid, proof agent_rule_revocation_authority, event_key uuid
) RETURNS void LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  saved agent_standing_rules;
BEGIN
  SELECT * INTO saved FROM agent_standing_rules WHERE organization=caller.organization
    AND id=grant_key;
  IF NOT FOUND OR proof.checked_in IS DISTINCT FROM pg_current_xact_id()
     OR proof.respondent IS DISTINCT FROM caller OR caller.submitter IS NULL
     OR proof.rule_id IS DISTINCT FROM grant_key OR proof.authority_ref IS NULL
     OR proof.verdict IS DISTINCT FROM 'allow' THEN
    RAISE EXCEPTION 'No current revocation authority' USING ERRCODE='42501';
  END IF;
  DELETE FROM agent_active_rules WHERE organization=saved.organization AND rule_id=grant_key;
  IF NOT FOUND THEN RAISE EXCEPTION 'Rule inactive' USING ERRCODE='55000'; END IF;
  INSERT INTO agent_audit(organization,id,run_id,actor,authority_agent_ref,agent_refs,event,target,outcome,detail_ref,at)
    VALUES(saved.organization,event_key,saved.run_id,caller.submitter,caller.authority_agent_ref,
      caller.agent_refs,'rule.revoked',grant_key::text,'applied',proof.authority_ref,clock_timestamp());
  INSERT INTO agent_rule_revocations VALUES(saved.organization,grant_key,event_key);
END
$body$;

UPDATE agent_schema_version SET version = 63;

--- migration:down
DROP FUNCTION agent_revoke_rule(agent_respondent,uuid,agent_rule_revocation_authority,uuid);
DROP TYPE agent_rule_revocation_authority;
DROP FUNCTION agent_standing_candidate(text,uuid,uuid,uuid);
DROP FUNCTION agent_save_standing_approval(agent_respondent,agent_reviewed_answer,
  agent_answer_authority,uuid,uuid,agent_rule_request,agent_standing_authority);
DROP TABLE agent_active_rules,agent_rule_revocations,agent_standing_rules;
DROP TYPE agent_standing_authority,agent_rule_request,agent_rule_scope;
UPDATE agent_schema_version SET version = 62;

--- migration:end
