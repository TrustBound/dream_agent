--- migration:up
-- The trusted adapter maps the source's stable observation identity once.
-- Neither the current worker nor the reporting attempt identifies an observation.
ALTER TABLE agent_action_attempts ADD CONSTRAINT agent_attempt_revision
  UNIQUE(organization,attempt_id,action_ref,revision);
CREATE TABLE agent_action_evidence (
  organization text NOT NULL,
  source_ref uuid NOT NULL,
  observation_id uuid NOT NULL,
  evidence_ref uuid NOT NULL,
  action_ref uuid NOT NULL,
  revision uuid NOT NULL,
  attempt_id uuid,
  observed_at timestamptz NOT NULL,
  fact_ref uuid NOT NULL,
  receipt_ref uuid,
  PRIMARY KEY(organization,source_ref,observation_id),
  UNIQUE(organization,evidence_ref),
  FOREIGN KEY(organization,action_ref,revision) REFERENCES agent_action_revisions,
  FOREIGN KEY(organization,attempt_id,action_ref,revision) REFERENCES agent_action_attempts
    (organization,attempt_id,action_ref,revision),
  FOREIGN KEY(organization,fact_ref) REFERENCES agent_content_records,
  FOREIGN KEY(organization,receipt_ref) REFERENCES agent_content_records
);
CREATE INDEX agent_evidence_for_action ON agent_action_evidence(organization,action_ref,revision);
ALTER TABLE agent_action_evidence ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_action_evidence FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_action_evidence USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_keep_action_evidence BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_action_evidence FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- Replaying a source event returns the original evidence, even after removal.
-- A different reporting attempt cannot rewrite original attribution.
CREATE FUNCTION agent_save_action_evidence(item agent_action_evidence)
RETURNS agent_action_evidence LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  saved agent_action_evidence;
BEGIN
  IF item.attempt_id IS NOT NULL AND NOT EXISTS (
    SELECT FROM agent_action_attempts a WHERE (a.organization,a.attempt_id,a.action_ref,a.revision)
      =(item.organization,item.attempt_id,item.action_ref,item.revision)
  ) THEN
    RAISE EXCEPTION 'Unrelated evidence attempt' USING ERRCODE='55000';
  END IF;
  INSERT INTO agent_action_evidence SELECT item.*
    ON CONFLICT (organization,source_ref,observation_id) DO NOTHING RETURNING * INTO saved;
  IF FOUND THEN RETURN saved; END IF;
  SELECT * INTO STRICT saved FROM agent_action_evidence e
    WHERE (e.organization,e.source_ref,e.observation_id)
      =(item.organization,item.source_ref,item.observation_id);
  IF (saved.action_ref,saved.revision,saved.observed_at,saved.fact_ref,saved.receipt_ref)
     IS DISTINCT FROM (item.action_ref,item.revision,item.observed_at,item.fact_ref,item.receipt_ref) THEN
    RAISE EXCEPTION 'Conflicting observation' USING ERRCODE='55000';
  END IF;
  RETURN saved;
END
$body$;
UPDATE agent_schema_version SET version=70;
--- migration:down
DROP FUNCTION agent_save_action_evidence(agent_action_evidence);
DROP TABLE agent_action_evidence;
ALTER TABLE agent_action_attempts DROP CONSTRAINT agent_attempt_revision;
UPDATE agent_schema_version SET version=69;
--- migration:end
