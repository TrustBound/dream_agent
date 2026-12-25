--- migration:up
-- The trusted adapter references authenticated ciphertext, never cleartext
-- browser state, codes or verifier material. Only a committed transition
-- from pending to consumed permits the adapter to advance this sign-in.
CREATE TABLE agent_mcp_sign_ins (
  organization text COLLATE "C" NOT NULL,
  sign_in_id uuid NOT NULL,
  account text COLLATE "C" NOT NULL,
  browser_session uuid NOT NULL,
  binding_ref uuid NOT NULL,
  payload_ref uuid NOT NULL,
  consumed_in xid8,
  PRIMARY KEY (organization,sign_in_id)
);
ALTER TABLE agent_mcp_sign_ins ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_mcp_sign_ins FORCE ROW LEVEL SECURITY;
CREATE POLICY sign_in_owner ON agent_mcp_sign_ins
  USING (organization=NULLIF(current_setting('dream_agent.organization',true),'')
     AND jsonb_build_array(organization,account)::text COLLATE "C" =
         current_setting('dream_agent.mcp_principal',true));

CREATE FUNCTION agent_keep_state_receipt() RETURNS trigger LANGUAGE plpgsql AS $body$
BEGIN
  IF OLD.consumed_in IS NOT NULL OR NEW.consumed_in IS DISTINCT FROM pg_current_xact_id() THEN
    RAISE EXCEPTION 'Invalid sign-in transition' USING ERRCODE='23514';
  END IF;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_keep_state_receipt BEFORE UPDATE ON agent_mcp_sign_ins
  FOR EACH ROW EXECUTE FUNCTION agent_keep_state_receipt();

CREATE TYPE agent_mcp_state_check AS (
  organization text, account text, sign_in_id uuid, browser_session uuid,
  binding_ref uuid, payload_ref uuid, checked_in xid8, verified boolean
);

-- An adapter locks and authenticates the sealed record, verifies browser
-- state, the live binding and application policy, then consumes under lock.
CREATE FUNCTION agent_consume_mcp_state(proof agent_mcp_state_check)
RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE consumed uuid;
BEGIN
  IF proof.verified IS NOT TRUE OR proof.checked_in IS DISTINCT FROM pg_current_xact_id() THEN
    RAISE EXCEPTION 'Missing current browser verification' USING ERRCODE='42501';
  END IF;
  UPDATE agent_mcp_sign_ins AS pending SET consumed_in=proof.checked_in
    WHERE pending.organization=proof.organization AND pending.account=proof.account
      AND pending.sign_in_id=proof.sign_in_id AND pending.browser_session=proof.browser_session
      AND pending.binding_ref=proof.binding_ref AND pending.payload_ref=proof.payload_ref
      AND pending.consumed_in IS NULL
    RETURNING pending.sign_in_id INTO consumed;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Sign-in unavailable' USING ERRCODE='55000';
  END IF;
  RETURN consumed;
END
$body$;
UPDATE agent_schema_version SET version = 59;

--- migration:down
DROP FUNCTION agent_consume_mcp_state(agent_mcp_state_check);
DROP TYPE agent_mcp_state_check;
DROP TABLE agent_mcp_sign_ins;
DROP FUNCTION agent_keep_state_receipt();
UPDATE agent_schema_version SET version = 58;

--- migration:end
