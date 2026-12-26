--- migration:up
-- The step payload owns the removable note text. Its key and receipt
-- survive content deletion and prevent another append during recovery.
ALTER TABLE agent_workflow_observations
  DROP CONSTRAINT agent_workflow_observations_kind_check,
  ADD CONSTRAINT agent_workflow_observations_kind_check
    CHECK (kind IN ('clock','random','delay','question','tool','note'));
UPDATE agent_schema_version SET version=95;

--- migration:down
-- Refuse to reinterpret or delete a note that is already in the journal.
ALTER TABLE agent_workflow_observations
  DROP CONSTRAINT agent_workflow_observations_kind_check,
  ADD CONSTRAINT agent_workflow_observations_kind_check
    CHECK (kind IN ('clock','random','delay','question','tool'));
UPDATE agent_schema_version SET version=94;
--- migration:end
