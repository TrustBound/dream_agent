--- migration:up
-- Omission applies only when creating a session. Continue and hand off
-- using the persisted choice, including sessions created before upgrade.
ALTER TABLE agent_sessions ALTER COLUMN input_order SET DEFAULT 'shared';
CREATE TRIGGER agent_keep_session_order BEFORE UPDATE ON agent_sessions
  FOR EACH ROW WHEN (OLD.input_order IS DISTINCT FROM NEW.input_order)
  EXECUTE FUNCTION agent_preserve_fact();

UPDATE agent_schema_version SET version = 41;

--- migration:down
DROP TRIGGER agent_keep_session_order ON agent_sessions;
ALTER TABLE agent_sessions ALTER COLUMN input_order DROP DEFAULT;
UPDATE agent_schema_version SET version = 40;

--- migration:end
