--- migration:up
-- Store the source and reversible encoding separately from the removable body.
-- For a scheduled publication the source record identifies the occurrence
-- and its organization without inventing an acting principal.
CREATE TABLE agent_topic_messages (
  id uuid PRIMARY KEY,
  organization text NOT NULL,
  topic text NOT NULL,
  codec_version text NOT NULL,
  message_key text NOT NULL,
  subject text,
  data_ref uuid NOT NULL,
  publisher_ref uuid NOT NULL,
  caused_by_run uuid,
  status text NOT NULL CHECK (status IN ('accepted','refused')),
  published_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization, id),
  FOREIGN KEY (organization, caused_by_run) REFERENCES agent_runs (organization, id)
);
CREATE INDEX agent_topic_messages_dedup
  ON agent_topic_messages (organization, topic, message_key, published_at);
CREATE TRIGGER agent_preserve_publications
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_topic_messages
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- The subscriber identity survives renames. A session may hand off control
-- without moving the subscriber's subject mapping to a different agent.
ALTER TABLE agent_sessions ADD COLUMN active_agent uuid;
CREATE TABLE agent_subject_sessions (
  organization text NOT NULL,
  agent_ref uuid NOT NULL,
  subject text NOT NULL,
  session_id uuid NOT NULL,
  PRIMARY KEY (organization, agent_ref, subject),
  UNIQUE (organization, agent_ref, subject, session_id),
  FOREIGN KEY (organization, session_id) REFERENCES agent_sessions (organization, id)
);

ALTER TABLE agent_runs
  ADD COLUMN caused_by_message uuid,
  ADD CONSTRAINT agent_run_message FOREIGN KEY (organization, caused_by_message)
    REFERENCES agent_topic_messages (organization, id),
  ADD CONSTRAINT agent_run_delivery_identity
    UNIQUE (organization, id, caused_by_message, agent_ref, session_id);

CREATE TABLE agent_deliveries (
  id uuid PRIMARY KEY,
  organization text NOT NULL,
  message_id uuid NOT NULL,
  agent_ref uuid NOT NULL,
  subject text,
  session_id uuid,
  status text NOT NULL CHECK (status IN ('pending','started','refused')),
  run_id uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((status = 'started') = (run_id IS NOT NULL)),
  CHECK (run_id IS NULL OR session_id IS NOT NULL),
  UNIQUE (organization, id),
  UNIQUE (organization, message_id, agent_ref),
  UNIQUE (organization, run_id, message_id, agent_ref, session_id),
  FOREIGN KEY (organization, message_id) REFERENCES agent_topic_messages (organization, id),
  FOREIGN KEY (organization, session_id) REFERENCES agent_sessions (organization, id),
  FOREIGN KEY (organization, agent_ref, subject, session_id)
    REFERENCES agent_subject_sessions (organization, agent_ref, subject, session_id),
  FOREIGN KEY (organization, run_id, message_id, agent_ref, session_id)
    REFERENCES agent_runs (organization, id, caused_by_message, agent_ref, session_id)
);
CREATE INDEX agent_deliveries_pending ON agent_deliveries
  (organization, agent_ref, session_id) WHERE status = 'pending';

-- Insert the run, then link its delivery in the same transaction. A run
-- cannot commit with a message unless that delivery names this exact run.
ALTER TABLE agent_runs ADD CONSTRAINT agent_run_delivery
  FOREIGN KEY (organization, id, caused_by_message, agent_ref, session_id)
  REFERENCES agent_deliveries (organization, run_id, message_id, agent_ref, session_id)
  DEFERRABLE INITIALLY DEFERRED;

CREATE TRIGGER agent_preserve_message_cause
  BEFORE UPDATE OF caused_by_message ON agent_runs
  FOR EACH ROW WHEN (OLD.caused_by_message IS DISTINCT FROM NEW.caused_by_message)
  EXECUTE FUNCTION agent_preserve_fact();

-- A nullable subject must not allow the writer to omit a real subject and
-- bypass its session mapping. Publication facts are immutable.
CREATE FUNCTION agent_guard_delivery() RETURNS trigger
LANGUAGE plpgsql AS $guard$
DECLARE
  publication agent_topic_messages;
BEGIN
  IF TG_OP = 'INSERT' THEN
    SELECT * INTO publication FROM agent_topic_messages
      WHERE organization = NEW.organization AND id = NEW.message_id;
    IF NOT FOUND OR publication.status <> 'accepted' THEN
      RAISE EXCEPTION 'No accepted publication in this organization'
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF NEW.subject IS NOT NULL AND NEW.subject IS DISTINCT FROM publication.subject THEN
      RAISE EXCEPTION 'Delivery subject does not match the publication'
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.subject := publication.subject;
    RETURN NEW;
  END IF;

  IF OLD.status = 'pending' THEN
    -- A subject can be resolved on acceptance or by the dispatcher.
    IF OLD.session_id IS NULL THEN
      OLD.session_id := NEW.session_id;
    END IF;
    OLD.status := NEW.status;
    OLD.run_id := NEW.run_id;
    IF OLD IS NOT DISTINCT FROM NEW THEN
      RETURN NEW;
    END IF;
  END IF;
  RAISE EXCEPTION 'Delivery identity and terminal bindings are immutable'
    USING ERRCODE = 'check_violation';
END
$guard$;
CREATE TRIGGER agent_bind_delivery BEFORE INSERT OR UPDATE ON agent_deliveries
  FOR EACH ROW EXECUTE FUNCTION agent_guard_delivery();
CREATE TRIGGER agent_preserve_deliveries BEFORE DELETE OR TRUNCATE ON agent_deliveries
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

ALTER TABLE agent_topic_messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_topic_messages FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_topic_messages
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

ALTER TABLE agent_subject_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_subject_sessions FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_subject_sessions
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

ALTER TABLE agent_deliveries ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_deliveries FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_deliveries
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

UPDATE agent_schema_version SET version = 9;

--- migration:down
DROP TRIGGER agent_preserve_message_cause ON agent_runs;
ALTER TABLE agent_runs DROP CONSTRAINT agent_run_delivery;
DROP TABLE agent_deliveries;
DROP FUNCTION agent_guard_delivery();
ALTER TABLE agent_runs
  DROP CONSTRAINT agent_run_delivery_identity,
  DROP CONSTRAINT agent_run_message,
  DROP COLUMN caused_by_message;
DROP TABLE agent_subject_sessions, agent_topic_messages;
ALTER TABLE agent_sessions DROP COLUMN active_agent;
UPDATE agent_schema_version SET version = 8;

--- migration:end
