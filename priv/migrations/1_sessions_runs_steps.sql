--- migration:up
-- Global migration metadata. No organization data is stored here.
CREATE TABLE agent_schema_version (version integer PRIMARY KEY);
CREATE UNIQUE INDEX agent_installed_schema ON agent_schema_version ((true));
INSERT INTO agent_schema_version (version) VALUES (1);

CREATE TABLE agent_sessions (
  id uuid PRIMARY KEY,
  organization text NOT NULL,
  created_by text NOT NULL,
  input_order text NOT NULL CHECK (input_order IN ('shared','per_source')),
  forked_from uuid,
  UNIQUE (organization, id),
  FOREIGN KEY (organization, forked_from) REFERENCES agent_sessions (organization, id),
  forked_at_sequence bigint,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE agent_run_trees (
  organization text NOT NULL,
  root_run_id uuid NOT NULL,
  owner uuid,
  generation bigint NOT NULL,
  lease_until timestamptz,
  PRIMARY KEY (organization, root_run_id),
  CHECK ((owner IS NULL) = (lease_until IS NULL))
);

CREATE TABLE agent_runs (
  id uuid PRIMARY KEY,
  session_id uuid NOT NULL,
  organization text NOT NULL,
  agent_name text NOT NULL,        -- display label at start
  agent_ref uuid NOT NULL,         -- stable registration
  definition_version text NOT NULL,
  run_version uuid NOT NULL,
  goal_ref uuid,
  root_run_id uuid NOT NULL,
  parent_run_id uuid,
  agent_path text NOT NULL,        -- trace label
  agent_refs uuid[] NOT NULL,      -- ordered delegation chain
  depth integer NOT NULL,
  status text NOT NULL CHECK (status IN ('ready', 'running', 'waiting', 'finished')),
  outcome jsonb,              -- execution tag and references to removable content
  started_by text NOT NULL,
  started_by_roles text[] NOT NULL,
  limits jsonb NOT NULL,           -- supplied by the caller
  mode text NOT NULL,              -- permission mode
  driver text NOT NULL CHECK (driver IN ('manual','automatic')),
  metadata_ref uuid,
  provider_state_ref uuid,
  turn integer NOT NULL DEFAULT 0,
  UNIQUE (organization, id),
  UNIQUE (organization, id, session_id),
  UNIQUE (organization, id, root_run_id),
  FOREIGN KEY (organization, session_id) REFERENCES agent_sessions (organization, id),
  FOREIGN KEY (organization, root_run_id) REFERENCES agent_run_trees,
  FOREIGN KEY (organization, parent_run_id, root_run_id)
    REFERENCES agent_runs (organization, id, root_run_id),
  crash_count integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  finished_at timestamptz
);
ALTER TABLE agent_runs ADD CONSTRAINT run_tree_shape CHECK (
  (id = root_run_id AND parent_run_id IS NULL)
  OR (id <> root_run_id AND parent_run_id IS NOT NULL AND parent_run_id <> id)
);
ALTER TABLE agent_run_trees ADD COLUMN root_identity uuid
  GENERATED ALWAYS AS (root_run_id) STORED;
ALTER TABLE agent_run_trees ADD FOREIGN KEY (organization, root_run_id, root_identity)
  REFERENCES agent_runs (organization, id, root_run_id) DEFERRABLE INITIALLY DEFERRED;

CREATE INDEX agent_runs_session ON agent_runs (organization, session_id);
CREATE INDEX agent_runs_root ON agent_runs (organization, root_run_id);

-- The session journal: one row per step.
CREATE TABLE agent_steps (
  session_id uuid NOT NULL,
  sequence bigint NOT NULL,
  run_id uuid NOT NULL,
  organization text NOT NULL,
  kind text NOT NULL CHECK (kind IN (
    'user_message', 'model_call', 'tool_call', 'decision', 'agent_spawned',
    'agent_report', 'notice', 'compaction', 'workflow_step', 'timer', 'cancel',
    'run_finished'
  )),
  state text NOT NULL CHECK (state IN ('started', 'finished')),
  call_id text,                   -- provider correlation only
  workflow_key text,
  definition_version text NOT NULL,
  payload_ref uuid,                -- original start facts
  result_ref uuid,                 -- result body, removable independently
  FOREIGN KEY (organization, run_id, session_id)
    REFERENCES agent_runs (organization, id, session_id),
  started_at timestamptz NOT NULL DEFAULT now(),
  finished_at timestamptz,
  CHECK ((state = 'finished') = (finished_at IS NOT NULL)),
  CHECK (state = 'finished' OR result_ref IS NULL),
  PRIMARY KEY (session_id, sequence)
);
CREATE UNIQUE INDEX agent_steps_workflow ON agent_steps
  (organization, run_id, definition_version, workflow_key) WHERE workflow_key IS NOT NULL;
ALTER TABLE agent_steps ADD UNIQUE (organization, session_id, sequence, run_id);
CREATE INDEX agent_steps_run ON agent_steps (organization, run_id, sequence);

-- A start can acquire a result exactly once. Compare the whole record so a
-- future column stays immutable unless explicitly made part of the finish.
CREATE FUNCTION agent_guard_step() RETURNS trigger
LANGUAGE plpgsql AS $guard$
BEGIN
  IF TG_OP = 'UPDATE' AND OLD.state = 'started' AND NEW.state = 'finished' THEN
    OLD.state := NEW.state;
    OLD.finished_at := NEW.finished_at;
    OLD.result_ref := NEW.result_ref;
    IF NEW IS NOT DISTINCT FROM OLD THEN
      RETURN NEW;
    END IF;
  END IF;
  RAISE EXCEPTION 'Journal start facts and completed steps are immutable'
    USING ERRCODE = 'check_violation';
END
$guard$;

CREATE TRIGGER agent_step_facts
  BEFORE UPDATE OR DELETE ON agent_steps
  FOR EACH ROW EXECUTE FUNCTION agent_guard_step();
CREATE TRIGGER agent_preserve_history
  BEFORE TRUNCATE ON agent_steps
  FOR EACH STATEMENT EXECUTE FUNCTION agent_guard_step();

-- Use the same policy for reads and writes. A reset custom setting can
-- return an empty string when a connection returns to the pool.

ALTER TABLE agent_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_sessions FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_sessions
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

ALTER TABLE agent_run_trees ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_run_trees FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_run_trees
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

ALTER TABLE agent_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_runs FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_runs
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

ALTER TABLE agent_steps ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_steps FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_steps
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

--- migration:down
DROP TABLE agent_steps, agent_runs, agent_run_trees, agent_sessions;
DROP FUNCTION agent_guard_step();
DROP TABLE agent_schema_version;

--- migration:end
