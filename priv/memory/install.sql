-- Optional, installed by the schema owner only for a configured collection.
-- Use one transaction on a trusted search path with pgvector available.
CREATE TABLE IF NOT EXISTS agent_memory_entries (
  organization text NOT NULL,
  collection uuid NOT NULL,
  reference uuid NOT NULL,
  owner_id text,
  everyone boolean NOT NULL,
  permitted_roles text[] NOT NULL,
  only_owner boolean NOT NULL,
  origin jsonb NOT NULL,
  document text NOT NULL,
  embedding vector NOT NULL,
  space uuid NOT NULL,
  PRIMARY KEY (organization,collection,reference),
  FOREIGN KEY (organization,reference)
    REFERENCES agent_content_bodies (organization,reference) ON DELETE CASCADE
);
ALTER TABLE agent_memory_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_memory_entries FORCE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS organization_wall ON agent_memory_entries;
CREATE POLICY organization_wall ON agent_memory_entries
 USING (organization=NULLIF(current_setting('dream_agent.organization',true),''));
