--- migration:up
-- Keep only references to the protected judge definition and score. The run's
-- execution result and goal assessment are never written by the judge.
CREATE TABLE agent_evaluations (
  organization text NOT NULL,
  id uuid NOT NULL,
  run_id uuid NOT NULL,
  run_version uuid NOT NULL,
  agent_ref uuid NOT NULL,
  definition_version text NOT NULL,
  judge_ref uuid NOT NULL,
  authority_ref uuid NOT NULL,
  budget_ref uuid NOT NULL,
  score_ref uuid NOT NULL,
  recorded_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (organization,id),
  FOREIGN KEY (organization,run_id) REFERENCES agent_runs(organization,id)
);
CREATE INDEX agent_evaluation_history ON agent_evaluations(organization,run_id,run_version);
ALTER TABLE agent_evaluations ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_evaluations FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_evaluations
  USING (organization=NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime'));

CREATE FUNCTION agent_check_evaluation_source() RETURNS trigger LANGUAGE plpgsql AS $check$
BEGIN
  PERFORM FROM agent_runs
    WHERE organization=NEW.organization AND id=NEW.run_id AND run_version=NEW.run_version
      AND agent_ref=NEW.agent_ref AND definition_version=NEW.definition_version
      AND status='finished' AND outcome->>'status'='completed'
    FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Evaluation source unavailable' USING ERRCODE='55000';
  END IF;
  RETURN NEW;
END
$check$;
CREATE TRIGGER agent_match_score BEFORE INSERT ON agent_evaluations
  FOR EACH ROW EXECUTE FUNCTION agent_check_evaluation_source();
CREATE TRIGGER agent_preserve_evaluations BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_evaluations FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
UPDATE agent_schema_version SET version = 42;

--- migration:down
DROP TABLE agent_evaluations;
DROP FUNCTION agent_check_evaluation_source();
UPDATE agent_schema_version SET version = 41;

--- migration:end
