--- migration:up
-- The existing tree foreign keys check the tenant, the actual root and
-- the immediate parent. Also prove that every parent chain reaches that
-- root. Every edge decreases depth by one, so a cycle cannot satisfy the
-- constraint, even when a statement inserts all its members at once.
ALTER TABLE agent_runs
  ADD COLUMN parent_depth integer GENERATED ALWAYS AS
    (CASE WHEN parent_run_id IS NOT NULL AND depth > 0 THEN depth - 1 END) STORED,
  ADD CONSTRAINT agent_run_depth CHECK (
    (parent_run_id IS NULL AND depth = 0)
    OR (parent_run_id IS NOT NULL AND depth > 0)
  ),
  ADD CONSTRAINT agent_run_at_depth UNIQUE (organization, id, root_run_id, depth);
ALTER TABLE agent_runs ADD CONSTRAINT agent_parent_at_depth
  FOREIGN KEY (organization, parent_run_id, root_run_id, parent_depth)
  REFERENCES agent_runs (organization, id, root_run_id, depth);

CREATE INDEX agent_runs_parent ON agent_runs (organization, parent_run_id, root_run_id);

UPDATE agent_schema_version SET version = 5;

--- migration:down
DROP INDEX agent_runs_parent;
ALTER TABLE agent_runs DROP CONSTRAINT agent_parent_at_depth;
ALTER TABLE agent_runs
  DROP CONSTRAINT agent_run_at_depth,
  DROP CONSTRAINT agent_run_depth,
  DROP COLUMN parent_depth;
UPDATE agent_schema_version SET version = 4;

--- migration:end
