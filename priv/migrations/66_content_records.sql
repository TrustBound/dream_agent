--- migration:up
-- Payload references live in the existing scoped event and message records.
-- Neither links nor identity records contain private text.
CREATE TABLE agent_content_records (
  organization text NOT NULL,
  reference uuid NOT NULL,
  PRIMARY KEY (organization,reference)
);
CREATE TABLE agent_content_bodies (
  organization text NOT NULL,
  reference uuid NOT NULL,
  body bytea NOT NULL,
  PRIMARY KEY (organization,reference),
  FOREIGN KEY (organization,reference) REFERENCES agent_content_records(organization,reference)
);
CREATE TABLE agent_content_removals (
  organization text NOT NULL,
  reference uuid NOT NULL,
  removed_at timestamptz NOT NULL,
  PRIMARY KEY (organization,reference),
  FOREIGN KEY (organization,reference) REFERENCES agent_content_records(organization,reference)
);
CREATE TABLE agent_content_sources (
  organization text NOT NULL,
  derived_ref uuid NOT NULL,
  source_ref uuid NOT NULL,
  PRIMARY KEY (organization,derived_ref,source_ref),
  FOREIGN KEY (organization,derived_ref) REFERENCES agent_content_records(organization,reference),
  FOREIGN KEY (organization,source_ref) REFERENCES agent_content_records(organization,reference)
);
CREATE INDEX agent_content_dependents ON agent_content_sources(organization,source_ref);

-- A body can only claim a fresh identity. A competing insert must wait on
-- the same key and cannot recreate a removed payload under an old reference.
CREATE FUNCTION agent_claim_content() RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  INSERT INTO agent_content_records VALUES(NEW.organization,NEW.reference);
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_claim_body BEFORE INSERT ON agent_content_bodies
  FOR EACH ROW EXECUTE FUNCTION agent_claim_content();
CREATE TRIGGER agent_preserve_body BEFORE UPDATE OR TRUNCATE ON agent_content_bodies
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- The harness chooses if and when to remove content. Every explicit deletion
-- must commit its marker or roll back together with the original bytes.
CREATE FUNCTION agent_mark_content_removed() RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  INSERT INTO agent_content_removals VALUES(OLD.organization,OLD.reference,clock_timestamp());
  RETURN OLD;
END
$body$;
CREATE TRIGGER agent_mark_body AFTER DELETE ON agent_content_bodies
  FOR EACH ROW EXECUTE FUNCTION agent_mark_content_removed();

CREATE FUNCTION agent_check_removal() RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  IF EXISTS(SELECT FROM agent_content_bodies WHERE organization=NEW.organization
    AND reference=NEW.reference) THEN
    RAISE EXCEPTION 'Body remains available' USING ERRCODE='23514';
  END IF;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_require_absence BEFORE INSERT ON agent_content_removals
  FOR EACH ROW EXECUTE FUNCTION agent_check_removal();

ALTER TABLE agent_content_records ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_content_records FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_content_records USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_keep_content_records
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_content_records
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
ALTER TABLE agent_content_bodies ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_content_bodies FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_content_bodies USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
ALTER TABLE agent_content_removals ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_content_removals FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_content_removals USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_keep_content_removals
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_content_removals
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
ALTER TABLE agent_content_sources ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_content_sources FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_content_sources USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_keep_content_sources
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_content_sources
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

UPDATE agent_schema_version SET version=66;
--- migration:down
DROP TABLE agent_content_sources,agent_content_removals,agent_content_bodies,agent_content_records;
DROP FUNCTION agent_check_removal();
DROP FUNCTION agent_mark_content_removed();
DROP FUNCTION agent_claim_content();
UPDATE agent_schema_version SET version=65;
--- migration:end
