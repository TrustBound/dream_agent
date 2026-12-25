--- migration:up
-- Keep each definition and judgment as a separate fact. Private text lives
-- in the content store. The trusted adapter verifies owners and evidence.
CREATE TYPE agent_goal_result AS ENUM ('achieved','partially_achieved','unmet','unknown','not_assessed');
CREATE TABLE agent_goals (
  organization text NOT NULL,
  goal_ref uuid NOT NULL,
  version uuid NOT NULL,
  owner_ref uuid NOT NULL,
  evaluator_ref uuid NOT NULL,
  definition_ref uuid NOT NULL,
  recorded_in xid8 NOT NULL DEFAULT pg_current_xact_id(),
  PRIMARY KEY(organization,goal_ref,version),
  UNIQUE(organization,goal_ref,version,evaluator_ref),
  FOREIGN KEY(organization,definition_ref) REFERENCES agent_content_records
);
CREATE TABLE agent_requirements (
  organization text NOT NULL,
  goal_ref uuid NOT NULL,
  version uuid NOT NULL,
  requirement_ref uuid NOT NULL,
  definition_ref uuid NOT NULL,
  PRIMARY KEY(organization,goal_ref,version,requirement_ref),
  FOREIGN KEY(organization,goal_ref,version) REFERENCES agent_goals,
  FOREIGN KEY(organization,definition_ref) REFERENCES agent_content_records
);
ALTER TABLE agent_runs ADD CONSTRAINT agent_goal_run UNIQUE(organization,id,goal_ref);
CREATE TABLE agent_goal_runs (
  organization text NOT NULL,
  goal_ref uuid NOT NULL,
  version uuid NOT NULL,
  run_id uuid NOT NULL,
  PRIMARY KEY(organization,goal_ref,version,run_id),
  FOREIGN KEY(organization,goal_ref,version) REFERENCES agent_goals,
  FOREIGN KEY(organization,run_id,goal_ref) REFERENCES agent_runs(organization,id,goal_ref)
);
CREATE TABLE agent_assessments (
  organization text NOT NULL,
  id uuid NOT NULL,
  goal_ref uuid NOT NULL,
  version uuid NOT NULL,
  evaluator_ref uuid NOT NULL,
  assessed_at timestamptz NOT NULL,
  overall agent_goal_result NOT NULL,
  basis_ref uuid NOT NULL,
  evidence_refs uuid[] NOT NULL CHECK (array_position(evidence_refs,NULL) IS NULL),
  recorded_in xid8 NOT NULL DEFAULT pg_current_xact_id(),
  PRIMARY KEY(organization,id),
  UNIQUE(organization,id,goal_ref,version),
  FOREIGN KEY(organization,goal_ref,version,evaluator_ref) REFERENCES agent_goals(organization,goal_ref,version,evaluator_ref),
  FOREIGN KEY(organization,basis_ref) REFERENCES agent_content_records
);
CREATE TABLE agent_assessment_runs (
  organization text NOT NULL,
  assessment_id uuid NOT NULL,
  goal_ref uuid NOT NULL,
  version uuid NOT NULL,
  run_id uuid NOT NULL,
  PRIMARY KEY(organization,assessment_id,run_id),
  FOREIGN KEY(organization,assessment_id,goal_ref,version) REFERENCES agent_assessments(organization,id,goal_ref,version),
  FOREIGN KEY(organization,goal_ref,version,run_id) REFERENCES agent_goal_runs(organization,goal_ref,version,run_id)
);
CREATE INDEX agent_run_assessments ON agent_assessment_runs(organization,run_id);
CREATE TABLE agent_requirement_results (
  organization text NOT NULL,
  assessment_id uuid NOT NULL,
  goal_ref uuid NOT NULL,
  version uuid NOT NULL,
  requirement_ref uuid NOT NULL,
  result agent_goal_result NOT NULL,
  evidence_refs uuid[] NOT NULL CHECK (array_position(evidence_refs,NULL) IS NULL),
  PRIMARY KEY(organization,assessment_id,requirement_ref),
  FOREIGN KEY(organization,assessment_id,goal_ref,version) REFERENCES agent_assessments(organization,id,goal_ref,version),
  FOREIGN KEY(organization,goal_ref,version,requirement_ref) REFERENCES agent_requirements
);
-- A new contribution belongs in a new assessment. Never append to an
-- already committed snapshot or change the requirements of a saved version.
CREATE FUNCTION agent_bind_goal_snapshot() RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  IF TG_TABLE_NAME IN ('agent_goals','agent_assessments') THEN
    NEW.recorded_in := pg_current_xact_id();
  ELSIF TG_TABLE_NAME='agent_requirements' THEN
    IF NOT EXISTS(SELECT FROM agent_goals g WHERE (g.organization,g.goal_ref,g.version,g.recorded_in)
        =(NEW.organization,NEW.goal_ref,NEW.version,pg_current_xact_id())) THEN
      RAISE EXCEPTION 'Goal definition unavailable' USING ERRCODE='55000';
    END IF;
  ELSIF NOT EXISTS(SELECT FROM agent_assessments a WHERE (a.organization,a.id,a.recorded_in)
      =(NEW.organization,NEW.assessment_id,pg_current_xact_id())) THEN
    RAISE EXCEPTION 'Assessment unavailable' USING ERRCODE='55000';
  END IF;
  RETURN NEW;
END
$body$;
ALTER TABLE agent_goals ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_goals FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_goals USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_preserve_goal_fact BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_goals
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_bind_snapshot BEFORE INSERT ON agent_goals
  FOR EACH ROW EXECUTE FUNCTION agent_bind_goal_snapshot();
ALTER TABLE agent_requirements ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_requirements FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_requirements USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_preserve_goal_fact BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_requirements
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_bind_snapshot BEFORE INSERT ON agent_requirements
  FOR EACH ROW EXECUTE FUNCTION agent_bind_goal_snapshot();
ALTER TABLE agent_goal_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_goal_runs FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_goal_runs USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_preserve_goal_fact BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_goal_runs
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
ALTER TABLE agent_assessments ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_assessments FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_assessments USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_preserve_goal_fact BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_assessments
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_bind_snapshot BEFORE INSERT ON agent_assessments
  FOR EACH ROW EXECUTE FUNCTION agent_bind_goal_snapshot();
ALTER TABLE agent_assessment_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_assessment_runs FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_assessment_runs USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_preserve_goal_fact BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_assessment_runs
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_bind_snapshot BEFORE INSERT ON agent_assessment_runs
  FOR EACH ROW EXECUTE FUNCTION agent_bind_goal_snapshot();
ALTER TABLE agent_requirement_results ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_requirement_results FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_requirement_results USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_preserve_goal_fact BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_requirement_results
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_bind_snapshot BEFORE INSERT ON agent_requirement_results
  FOR EACH ROW EXECUTE FUNCTION agent_bind_goal_snapshot();
UPDATE agent_schema_version SET version=72;
--- migration:down
DROP TABLE agent_requirement_results,agent_assessment_runs,agent_assessments,
  agent_goal_runs,agent_requirements,agent_goals;
DROP FUNCTION agent_bind_goal_snapshot();
ALTER TABLE agent_runs DROP CONSTRAINT agent_goal_run;
DROP TYPE agent_goal_result;
UPDATE agent_schema_version SET version=71;
--- migration:end
