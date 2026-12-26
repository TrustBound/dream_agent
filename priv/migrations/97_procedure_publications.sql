--- migration:up
-- Content identity survives removal. The existing content graph holds
-- source references. Neither table stores instructions or a display copy.
CREATE TABLE agent_procedure_versions (
  organization text NOT NULL,
  procedure_ref uuid NOT NULL,
  version text NOT NULL,
  content_ref uuid NOT NULL,
  PRIMARY KEY (organization, procedure_ref, version),
  FOREIGN KEY (organization, content_ref)
    REFERENCES agent_content_records (organization, reference)
);

-- Only the trusted policy writer records a verdict. A version alone never
-- grants authority. Recheck the exact version and sources before loading.
CREATE TABLE agent_procedure_publications (
  organization text NOT NULL,
  decision_ref uuid NOT NULL,
  procedure_ref uuid NOT NULL,
  version text NOT NULL,
  publisher text NOT NULL,
  authority_agent_ref uuid,
  agent_refs uuid[] NOT NULL,
  policy_ref text,
  policy_version text,
  verdict text NOT NULL CHECK (verdict IN ('allow','ask','deny')),
  decided_at timestamptz NOT NULL,
  PRIMARY KEY (organization, decision_ref),
  FOREIGN KEY (organization, procedure_ref, version)
    REFERENCES agent_procedure_versions (organization, procedure_ref, version)
);
CREATE INDEX agent_procedure_decisions ON agent_procedure_publications
  (organization, procedure_ref, version);

ALTER TABLE agent_procedure_versions ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_procedure_versions FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_procedure_versions USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_keep_procedure_versions
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_procedure_versions
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

ALTER TABLE agent_procedure_publications ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_procedure_publications FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_procedure_publications USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_keep_procedure_publications
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_procedure_publications
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

UPDATE agent_schema_version SET version=97;

--- migration:down
DROP TABLE agent_procedure_publications, agent_procedure_versions;
UPDATE agent_schema_version SET version=96;
--- migration:end
