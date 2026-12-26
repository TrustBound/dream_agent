--- migration:up
-- Register an external handle before dispatching a copy. The registry maps
-- opaque handles to processors in application storage, outside the audit log.
CREATE TABLE agent_external_copies (
  organization text NOT NULL,
  copy_ref uuid NOT NULL,
  content_ref uuid NOT NULL,
  PRIMARY KEY (organization,copy_ref),
  FOREIGN KEY (organization,content_ref)
    REFERENCES agent_content_records(organization,reference)
);
CREATE INDEX agent_copies_by_content ON agent_external_copies(organization,content_ref);
ALTER TABLE agent_external_copies ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_external_copies FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_external_copies USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_keep_copy_refs BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_external_copies FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- Locate direct and transitive copies even when a marker was restored before
-- the links. Return one row per affected reference and external handle. A NULL
-- handle is a local dependency only. This never asserts remote erasure.
CREATE FUNCTION agent_invalidated_copies(removed uuid)
RETURNS TABLE(content_ref uuid,copy_ref uuid)
LANGUAGE sql STABLE SECURITY INVOKER AS $body$
  WITH RECURSIVE affected(organization,reference) AS (
    SELECT r.organization,r.reference FROM agent_content_removals r
      WHERE r.reference=removed
        AND r.organization=NULLIF(current_setting('dream_agent.organization',true),'')
    UNION
    SELECT a.organization,s.derived_ref FROM affected a
      JOIN agent_content_sources s
        ON (s.organization,s.source_ref)=(a.organization,a.reference)
  )
  SELECT a.reference,c.copy_ref
    FROM affected a LEFT JOIN agent_external_copies c
      ON (c.organization,c.content_ref)=(a.organization,a.reference)
$body$;

UPDATE agent_schema_version SET version=99;
--- migration:down
DROP FUNCTION agent_invalidated_copies(uuid);
DROP TABLE agent_external_copies;
UPDATE agent_schema_version SET version=98;
--- migration:end
