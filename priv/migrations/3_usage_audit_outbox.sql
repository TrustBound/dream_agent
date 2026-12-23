--- migration:up
-- A dispatch can be billable even if no response was received.
CREATE TABLE agent_billable_attempts (
  organization text NOT NULL,
  attempt_id uuid NOT NULL,
  run_id uuid NOT NULL,
  session_id uuid NOT NULL,
  sequence bigint NOT NULL,
  provider text NOT NULL,
  model text NOT NULL,
  started_at timestamptz NOT NULL,
  PRIMARY KEY (organization, attempt_id),
  UNIQUE (organization, attempt_id, session_id, sequence, run_id, provider, model),
  FOREIGN KEY (organization, session_id, sequence, run_id)
    REFERENCES agent_steps (organization, session_id, sequence, run_id)
);

-- Store only explicitly declared cost caps. No row is needed for uncapped work.
CREATE TABLE agent_budgets (
  organization text NOT NULL,
  id uuid NOT NULL,
  scope text NOT NULL,
  amount numeric NOT NULL,
  unit text NOT NULL,
  spend_mode text NOT NULL CHECK (spend_mode IN ('reported_spend', 'reservation')),
  PRIMARY KEY (organization, id)
);

-- One attempt may count against several budgets. A missing outstanding amount
-- means the unresolved cost is unknown. It cannot be counted as zero.
CREATE TABLE agent_exposure (
  organization text NOT NULL,
  budget_id uuid NOT NULL,
  attempt_id uuid NOT NULL,
  bound_amount numeric,
  outstanding_amount numeric,
  price_version text,
  conversion_version text,
  settled_at timestamptz,
  PRIMARY KEY (organization, budget_id, attempt_id),
  FOREIGN KEY (organization, budget_id) REFERENCES agent_budgets,
  FOREIGN KEY (organization, attempt_id) REFERENCES agent_billable_attempts
);

CREATE TABLE agent_usage (
  id uuid PRIMARY KEY,
  organization text NOT NULL,
  run_id uuid NOT NULL,
  root_run_id uuid NOT NULL,
  session_id uuid NOT NULL,
  sequence bigint NOT NULL,
  provider text NOT NULL,
  model text NOT NULL,
  attempt_id uuid NOT NULL,
  provider_message_id text,
  input_tokens bigint NOT NULL,
  output_tokens bigint NOT NULL,
  cache_write_tokens bigint NOT NULL,
  cache_read_tokens bigint NOT NULL,
  requests integer NOT NULL,
  tool_uses integer NOT NULL,
  cost_microdollars bigint,        -- NULL when no price is set and no cost cap applies
  price_version text,
  converted_amount bigint,
  conversion_unit text,
  conversion_version text,
  at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (organization, attempt_id),
  FOREIGN KEY (organization, attempt_id, session_id, sequence, run_id, provider, model)
    REFERENCES agent_billable_attempts
      (organization, attempt_id, session_id, sequence, run_id, provider, model),
  UNIQUE (organization, root_run_id, provider, provider_message_id),
  FOREIGN KEY (organization, run_id, root_run_id)
    REFERENCES agent_runs (organization, id, root_run_id),
  FOREIGN KEY (organization, run_id, session_id)
    REFERENCES agent_runs (organization, id, session_id)
);

CREATE TABLE agent_audit (
  id uuid PRIMARY KEY,
  organization text NOT NULL,
  run_id uuid,
  actor text NOT NULL,             -- display label or system source
  authority_agent_ref uuid,        -- self-authority, when applicable
  agent_refs uuid[] NOT NULL,      -- delegation chain at the event
  event text NOT NULL,             -- for example tool.allowed, tool.denied, decision.refused, run.cancelled
  target text NOT NULL,
  outcome text NOT NULL,
  detail_ref uuid,               -- optional, removable, never a secret
  FOREIGN KEY (organization, run_id) REFERENCES agent_runs (organization, id),
  at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX agent_usage_run ON agent_usage (organization, run_id, sequence);
CREATE INDEX agent_audit_run ON agent_audit (organization, run_id, at);

-- Allocate the position under the feed lock in the writer transaction.
-- A child step number is only provenance, never a combined cursor.
CREATE TABLE agent_feeds (
  organization text NOT NULL,
  id uuid NOT NULL,
  root_run_id uuid NOT NULL,
  PRIMARY KEY (organization, id),
  UNIQUE (organization, id, root_run_id),
  FOREIGN KEY (organization, root_run_id) REFERENCES agent_run_trees
);

CREATE TABLE agent_feed_entries (
  organization text NOT NULL,
  feed_id uuid NOT NULL,
  position bigint NOT NULL,
  event_id uuid NOT NULL,
  root_run_id uuid NOT NULL,
  run_id uuid NOT NULL,
  session_id uuid NOT NULL,
  step_sequence bigint,
  event text NOT NULL,
  visibility text NOT NULL CHECK (visibility IN ('public', 'diagnostic')),
  payload_ref uuid,
  provenance_ref uuid,
  at timestamptz NOT NULL,
  PRIMARY KEY (organization, feed_id, position),
  UNIQUE (organization, event_id),
  FOREIGN KEY (organization, feed_id, root_run_id)
    REFERENCES agent_feeds (organization, id, root_run_id),
  FOREIGN KEY (organization, run_id, root_run_id)
    REFERENCES agent_runs (organization, id, root_run_id),
  FOREIGN KEY (organization, run_id, session_id)
    REFERENCES agent_runs (organization, id, session_id),
  FOREIGN KEY (organization, session_id, step_sequence, run_id)
    REFERENCES agent_steps (organization, session_id, sequence, run_id)
);

CREATE TRIGGER agent_audit_preserve
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_audit
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_feed_entries_preserve
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_feed_entries
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

ALTER TABLE agent_billable_attempts ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_billable_attempts FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_billable_attempts
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

ALTER TABLE agent_budgets ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_budgets FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_budgets
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

ALTER TABLE agent_exposure ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_exposure FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_exposure
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

ALTER TABLE agent_usage ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_usage FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_usage
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

ALTER TABLE agent_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_audit FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_audit
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

ALTER TABLE agent_feeds ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_feeds FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_feeds
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

ALTER TABLE agent_feed_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_feed_entries FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_feed_entries
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

UPDATE agent_schema_version SET version = 3;

--- migration:down
DROP TABLE agent_usage, agent_exposure, agent_budgets, agent_billable_attempts,
           agent_audit, agent_feed_entries, agent_feeds;
UPDATE agent_schema_version SET version = 2;

--- migration:end
