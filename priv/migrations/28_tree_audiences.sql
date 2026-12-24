--- migration:up
-- Write the audience alongside the new tree. A missing record cannot
-- establish that a run was private. Keep membership and roles live.
CREATE TABLE agent_tree_audiences (
  organization text NOT NULL,
  root_run_id uuid NOT NULL,
  reader_ids text[] NOT NULL,
  PRIMARY KEY (organization, root_run_id),
  FOREIGN KEY (organization, root_run_id)
    REFERENCES agent_run_trees (organization, root_run_id),
  CHECK (array_position(reader_ids, NULL) IS NULL)
);

ALTER TABLE agent_tree_audiences ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_tree_audiences FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_tree_audiences
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

-- Resolve the same accountable person and reader identities from any
-- member, even after a handoff. No permission is implied by this lookup.
CREATE FUNCTION agent_load_run_audience(tenant text, member uuid)
RETURNS TABLE (starter text, readers text[])
LANGUAGE sql STABLE SECURITY INVOKER AS $body$
  SELECT lead.started_by, a.reader_ids
  FROM agent_runs r
  JOIN agent_tree_audiences a ON (a.organization,a.root_run_id)=(r.organization,r.root_run_id)
  JOIN agent_runs lead ON (lead.organization,lead.id)=(a.organization,a.root_run_id)
  WHERE r.organization=tenant AND r.id=member
$body$;

UPDATE agent_schema_version SET version = 28;

--- migration:down
DROP FUNCTION agent_load_run_audience(text,uuid);
DROP TABLE agent_tree_audiences;
UPDATE agent_schema_version SET version = 27;

--- migration:end
