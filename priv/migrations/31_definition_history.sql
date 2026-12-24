--- migration:up
-- Store immutable registration identities here. Resolve the descriptor in
-- the harness's trusted catalog. Never serialize executable code or infer
-- an old definition from the current registration.
CREATE TABLE agent_definitions (
  organization text NOT NULL,
  agent_ref uuid NOT NULL,
  definition_version text NOT NULL,
  descriptor_ref uuid NOT NULL,
  PRIMARY KEY (organization,agent_ref,definition_version)
);

-- A run may pause under several definitions over its lifetime. Preserve
-- the original association even when the run later advances or migrates.
CREATE TABLE agent_definition_pins (
  organization text NOT NULL,
  run_id uuid NOT NULL,
  run_version uuid NOT NULL,
  agent_ref uuid NOT NULL,
  definition_version text NOT NULL,
  recorded_in xid8 NOT NULL,
  PRIMARY KEY (organization,run_id,run_version),
  UNIQUE (organization,run_id,run_version,agent_ref,definition_version),
  FOREIGN KEY (organization,run_id) REFERENCES agent_runs(organization,id),
  FOREIGN KEY (organization,agent_ref,definition_version) REFERENCES agent_definitions
);

CREATE FUNCTION agent_check_definition_pin() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  PERFORM 1 FROM agent_runs r WHERE r.organization=NEW.organization
    AND r.id=NEW.run_id AND r.run_version=NEW.run_version
    AND r.agent_ref=NEW.agent_ref AND r.definition_version=NEW.definition_version
    AND r.status='waiting' FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Paused definition has changed' USING ERRCODE='55000';
  END IF;
  NEW.recorded_in := pg_current_xact_id();
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_check_definition_pin BEFORE INSERT ON agent_definition_pins
  FOR EACH ROW EXECUTE FUNCTION agent_check_definition_pin();

-- Only registrations in the trusted catalog participate. Existing pauses
-- require an explicit, verified pin. Never infer one from a new deployment.
CREATE FUNCTION agent_pin_definition() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  IF TG_OP='UPDATE' AND OLD.status='waiting' AND OLD.run_version=NEW.run_version
     AND OLD.agent_ref=NEW.agent_ref AND OLD.definition_version=NEW.definition_version THEN
    RETURN NEW;
  END IF;
  INSERT INTO agent_definition_pins(organization,run_id,run_version,agent_ref,definition_version)
    SELECT organization,NEW.id,NEW.run_version,agent_ref,definition_version FROM agent_definitions
    WHERE organization=NEW.organization AND agent_ref=NEW.agent_ref
      AND definition_version=NEW.definition_version;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_pin_definition AFTER INSERT OR UPDATE OF status,run_version,agent_ref,definition_version
  ON agent_runs FOR EACH ROW WHEN (NEW.status='waiting') EXECUTE FUNCTION agent_pin_definition();

-- A validation record cannot, by itself, authorize a migration. Keep
-- failed evaluations as history. A resulting version identifies a committed
-- transition and must agree with the target pin of the same paused run.
CREATE TABLE agent_definition_transitions (
  organization text NOT NULL,
  id uuid NOT NULL,
  run_id uuid NOT NULL,
  original_version uuid NOT NULL,
  target_agent_ref uuid NOT NULL,
  target_definition_version text NOT NULL,
  resulting_version uuid,
  actor text NOT NULL,
  authority_agent_ref uuid,
  agent_refs uuid[] NOT NULL,
  authority_ref uuid NOT NULL,
  mapping_ref uuid NOT NULL,
  valid boolean NOT NULL,
  validation_ref uuid NOT NULL,
  recorded_in xid8 NOT NULL,
  at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (organization,id),
  UNIQUE (organization,id,run_id),
  UNIQUE (organization,run_id,resulting_version),
  CHECK (resulting_version IS NULL OR (valid AND resulting_version<>original_version)),
  FOREIGN KEY (organization,run_id,original_version) REFERENCES agent_definition_pins,
  FOREIGN KEY (organization,run_id,resulting_version,target_agent_ref,target_definition_version)
    REFERENCES agent_definition_pins(organization,run_id,run_version,agent_ref,definition_version),
  FOREIGN KEY (organization,target_agent_ref,target_definition_version) REFERENCES agent_definitions
);
CREATE UNIQUE INDEX agent_definition_applied ON agent_definition_transitions(organization,run_id,original_version)
  WHERE resulting_version IS NOT NULL;

-- Map a target key to its original committed journal fact. Payload removal
-- can make the result unavailable without changing that identity.
CREATE TABLE agent_definition_receipts (
  organization text NOT NULL,
  transition_id uuid NOT NULL,
  run_id uuid NOT NULL,
  session_id uuid NOT NULL,
  sequence bigint NOT NULL,
  target_key text NOT NULL,
  PRIMARY KEY (organization,transition_id,session_id,sequence,target_key),
  FOREIGN KEY (organization,transition_id,run_id) REFERENCES agent_definition_transitions(organization,id,run_id),
  FOREIGN KEY (organization,session_id,sequence,run_id) REFERENCES agent_steps(organization,session_id,sequence,run_id)
);

-- The disposition addresses an actual historical review. Its existence
-- does not imply that the old approval covers the new action.
CREATE TABLE agent_definition_reviews (
  organization text NOT NULL,
  transition_id uuid NOT NULL,
  run_id uuid NOT NULL,
  decision_id uuid NOT NULL,
  position bigint NOT NULL,
  disposition_ref uuid NOT NULL,
  PRIMARY KEY (organization,transition_id,decision_id,position),
  FOREIGN KEY (organization,transition_id,run_id) REFERENCES agent_definition_transitions(organization,id,run_id),
  FOREIGN KEY (organization,decision_id,run_id) REFERENCES agent_decisions(organization,id,run_id),
  FOREIGN KEY (organization,decision_id,position) REFERENCES agent_decision_records(organization,decision_id,position)
);

-- Resolve the original definition through the exact paused version. An
-- attempted transition and its links form one immutable unit.
CREATE FUNCTION agent_stamp_transition() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  NEW.recorded_in := pg_current_xact_id();
  IF NEW.valid AND NEW.resulting_version IS NOT NULL AND EXISTS(
      SELECT FROM agent_definition_pins WHERE organization=NEW.organization
        AND run_id=NEW.run_id AND run_version=NEW.resulting_version
        AND recorded_in<>NEW.recorded_in) THEN
    RAISE EXCEPTION 'Transition must commit with the resulting pause' USING ERRCODE='55000';
  END IF;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_stamp_transition BEFORE INSERT ON agent_definition_transitions
  FOR EACH ROW EXECUTE FUNCTION agent_stamp_transition();

CREATE FUNCTION agent_check_transition_link() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  IF NOT EXISTS(SELECT FROM agent_definition_transitions
        WHERE organization=NEW.organization AND id=NEW.transition_id AND run_id=NEW.run_id
          AND recorded_in=pg_current_xact_id()) THEN
    RAISE EXCEPTION 'Transition unavailable for attachment' USING ERRCODE='55000';
  END IF;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_check_transition_receipt BEFORE INSERT ON agent_definition_receipts
  FOR EACH ROW EXECUTE FUNCTION agent_check_transition_link();
CREATE TRIGGER agent_check_transition_review BEFORE INSERT ON agent_definition_reviews
  FOR EACH ROW EXECUTE FUNCTION agent_check_transition_link();

CREATE FUNCTION agent_check_definition_receipt() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  IF NOT EXISTS(SELECT FROM agent_steps s
        WHERE s.organization=NEW.organization AND s.session_id=NEW.session_id
          AND s.run_id=NEW.run_id AND s.sequence=NEW.sequence AND s.state='finished'
          AND s.result_ref IS NOT NULL) THEN
    RAISE EXCEPTION 'Expected a committed receipt' USING ERRCODE='55000';
  END IF;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_check_definition_receipt BEFORE INSERT ON agent_definition_receipts
  FOR EACH ROW EXECUTE FUNCTION agent_check_definition_receipt();

ALTER TABLE agent_definitions ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_definitions FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_definitions
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );
CREATE TRIGGER preserve_agent_definitions BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_definitions
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

ALTER TABLE agent_definition_pins ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_definition_pins FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_definition_pins
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );
CREATE TRIGGER preserve_agent_definition_pins BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_definition_pins
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

ALTER TABLE agent_definition_transitions ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_definition_transitions FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_definition_transitions
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );
CREATE TRIGGER preserve_agent_definition_transitions BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_definition_transitions
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

ALTER TABLE agent_definition_receipts ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_definition_receipts FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_definition_receipts
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );
CREATE TRIGGER preserve_agent_definition_receipts BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_definition_receipts
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

ALTER TABLE agent_definition_reviews ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_definition_reviews FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_definition_reviews
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );
CREATE TRIGGER preserve_agent_definition_reviews BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_definition_reviews
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

UPDATE agent_schema_version SET version = 31;

--- migration:down
DROP TRIGGER agent_pin_definition ON agent_runs;
DROP FUNCTION agent_pin_definition();
DROP TABLE agent_definition_reviews, agent_definition_receipts;
DROP TABLE agent_definition_transitions;
DROP TABLE agent_definition_pins;
DROP TABLE agent_definitions;
DROP FUNCTION agent_check_definition_receipt();
DROP FUNCTION agent_check_transition_link();
DROP FUNCTION agent_stamp_transition();
DROP FUNCTION agent_check_definition_pin();
UPDATE agent_schema_version SET version = 30;

--- migration:end
