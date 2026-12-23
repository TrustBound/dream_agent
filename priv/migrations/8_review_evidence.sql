--- migration:up
-- Keep only the locator and facts needed to scope it. The harness owns
-- the underlying evidence and the decision about who can supply it.
CREATE TABLE agent_review_evidence (
  organization text NOT NULL,
  id uuid NOT NULL,
  decision_id uuid NOT NULL,
  reviewed_version uuid NOT NULL,
  review_policy_ref text NOT NULL,
  review_policy_version text NOT NULL,
  action_ref uuid,
  revision uuid,
  CHECK ((action_ref IS NULL) = (revision IS NULL)),
  PRIMARY KEY (organization, id),
  FOREIGN KEY (organization, decision_id) REFERENCES agent_decisions (organization, id),
  FOREIGN KEY (organization, action_ref, revision) REFERENCES agent_action_revisions
);
ALTER TABLE agent_review_evidence ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_review_evidence FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_review_evidence
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );
CREATE TRIGGER agent_preserve_review_evidence
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_review_evidence
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- Snapshot the effective action on new events. Earlier rows stay intact.
ALTER TABLE agent_decision_records
  ADD COLUMN action_snapshot_recorded boolean,
  ADD COLUMN effective_action_ref uuid,
  ADD COLUMN effective_revision uuid;
CREATE INDEX agent_records_version ON agent_decision_records
  (organization, decision_id, effective_version);

CREATE INDEX agent_records_evidence ON agent_decision_records (organization, review_evidence_ref)
  WHERE review_evidence_ref IS NOT NULL;

-- Do not infer a binding for older references from a decision that may
-- already have changed. Their original history remains readable.
CREATE FUNCTION agent_guard_review_evidence() RETURNS trigger
LANGUAGE plpgsql AS $guard$
DECLARE
  effective uuid;
BEGIN
  SELECT d.version INTO effective FROM agent_decisions d
   WHERE d.organization = NEW.organization AND d.id = NEW.decision_id
     AND d.review_policy_ref = NEW.review_policy_ref
     AND d.review_policy_version = NEW.review_policy_version
     AND d.action_ref IS NOT DISTINCT FROM NEW.action_ref
     AND d.revision IS NOT DISTINCT FROM NEW.revision
   FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Evidence does not match the decision, policy or action revision'
      USING ERRCODE = 'foreign_key_violation';
  END IF;
  -- A different reviewed version needs a recorded snapshot. Current
  -- eligibility and the decision to accept an older view stay with policy.
  IF effective IS DISTINCT FROM NEW.reviewed_version
     AND NOT EXISTS (SELECT FROM agent_decision_records r
                      WHERE r.organization = NEW.organization AND r.decision_id = NEW.decision_id
                        AND r.effective_version = NEW.reviewed_version AND r.action_snapshot_recorded
                        AND r.effective_action_ref IS NOT DISTINCT FROM NEW.action_ref
                        AND r.effective_revision IS NOT DISTINCT FROM NEW.revision) THEN
    RAISE EXCEPTION 'No matching version of this decision and action'
      USING ERRCODE = 'foreign_key_violation';
  END IF;
  IF EXISTS (SELECT FROM agent_decision_records r
              WHERE r.organization = NEW.organization AND r.review_evidence_ref = NEW.id) THEN
    RAISE EXCEPTION 'An existing review record already cites this evidence'
      USING ERRCODE = 'unique_violation';
  END IF;
  RETURN NEW;
END
$guard$;

CREATE TRIGGER agent_bind_review_evidence
  BEFORE INSERT ON agent_review_evidence FOR EACH ROW
  EXECUTE FUNCTION agent_guard_review_evidence();

-- Check again when appending. The decision may have changed after the
-- evidence was registered. Never substitute the current decision version
-- for the version actually reviewed.
CREATE FUNCTION agent_guard_review_record() RETURNS trigger
LANGUAGE plpgsql AS $guard$
DECLARE
  current_decision agent_decisions;
BEGIN
  SELECT d.* INTO current_decision FROM agent_decisions d
   WHERE d.organization = NEW.organization AND d.id = NEW.decision_id
   FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No decision in this organization' USING ERRCODE = 'foreign_key_violation';
  END IF;
  IF current_decision.version IS DISTINCT FROM NEW.effective_version
     OR current_decision.review_policy_ref IS DISTINCT FROM NEW.review_policy_ref
     OR current_decision.review_policy_version IS DISTINCT FROM NEW.review_policy_version THEN
    RAISE EXCEPTION 'Record must identify the effective decision and policy'
      USING ERRCODE = 'check_violation';
  END IF;
  IF (NEW.effective_action_ref IS NOT NULL OR NEW.effective_revision IS NOT NULL)
     AND ROW(NEW.effective_action_ref, NEW.effective_revision) IS DISTINCT FROM
         ROW(current_decision.action_ref, current_decision.revision) THEN
    RAISE EXCEPTION 'Record names a different action revision' USING ERRCODE = 'check_violation';
  END IF;
  NEW.action_snapshot_recorded := true;
  NEW.effective_action_ref := current_decision.action_ref;
  NEW.effective_revision := current_decision.revision;
  IF NEW.review_evidence_ref IS NOT NULL AND NOT EXISTS (
    SELECT FROM agent_review_evidence e
     WHERE e.organization = NEW.organization AND e.id = NEW.review_evidence_ref
       AND e.decision_id = NEW.decision_id AND e.reviewed_version = NEW.reviewed_version
       AND e.review_policy_ref = NEW.review_policy_ref
       AND e.review_policy_version = NEW.review_policy_version
       AND e.action_ref IS NOT DISTINCT FROM current_decision.action_ref
       AND e.revision IS NOT DISTINCT FROM current_decision.revision
  ) THEN
    RAISE EXCEPTION 'No matching review evidence for this version and action'
      USING ERRCODE = 'foreign_key_violation';
  END IF;
  RETURN NEW;
END
$guard$;

CREATE TRIGGER agent_bind_review_record
  BEFORE INSERT ON agent_decision_records FOR EACH ROW
  EXECUTE FUNCTION agent_guard_review_record();

UPDATE agent_schema_version SET version = 8;

--- migration:down
DROP TRIGGER agent_bind_review_record ON agent_decision_records;
DROP FUNCTION agent_guard_review_record();
DROP INDEX agent_records_evidence, agent_records_version;
ALTER TABLE agent_decision_records
  DROP COLUMN action_snapshot_recorded, DROP COLUMN effective_action_ref, DROP COLUMN effective_revision;
DROP TABLE agent_review_evidence;
DROP FUNCTION agent_guard_review_evidence();
UPDATE agent_schema_version SET version = 7;

--- migration:end
