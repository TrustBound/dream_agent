--- migration:up
CREATE TABLE agent_action_revisions (
  organization text NOT NULL,
  action_ref uuid NOT NULL,
  revision uuid NOT NULL,
  details_ref uuid NOT NULL,
  PRIMARY KEY (organization, action_ref, revision)
);

CREATE TABLE agent_decisions (
  id uuid PRIMARY KEY,
  organization text NOT NULL,
  run_id uuid NOT NULL,
  root_run_id uuid NOT NULL,
  call_id text,
  version uuid NOT NULL,
  action_ref uuid,
  revision uuid,
  CHECK ((action_ref IS NULL) = (revision IS NULL)),
  UNIQUE (organization, id),
  UNIQUE (organization, id, run_id),
  FOREIGN KEY (organization, run_id, root_run_id)
    REFERENCES agent_runs (organization, id, root_run_id),
  FOREIGN KEY (organization, action_ref, revision) REFERENCES agent_action_revisions,
  kind text NOT NULL,              -- approval | question | plan
  asked_by text NOT NULL,          -- displayed path
  asked_by_refs uuid[] NOT NULL,   -- delegation chain at proposal
  subject_ref uuid NOT NULL,
  answered_by_role text,         -- role helper
  review_policy_ref text,        -- registered harness policy, scoped by organization
  review_policy_version text,
  CHECK ((review_policy_ref IS NULL) = (review_policy_version IS NULL)),
  CHECK ((answered_by_role IS NOT NULL) <> (review_policy_ref IS NOT NULL)),
  assigned_to text,
  timeline_ref uuid NOT NULL,
  status text NOT NULL CHECK (status IN ('open', 'closed')),
  outcome text,                    -- approved | approved_edited | denied | answered | defaulted | timed_out | cancelled
  answer_ref uuid,
  edits_ref uuid,
  reason_ref uuid,
  closed_by text,
  opened_at timestamptz NOT NULL DEFAULT now(),
  closed_at timestamptz,
  CHECK ((status = 'closed') = (closed_at IS NOT NULL)),
  CHECK ((status = 'closed') = (outcome IS NOT NULL))
);
CREATE INDEX agent_decisions_open ON agent_decisions (organization, answered_by_role) WHERE status = 'open';

CREATE INDEX agent_decisions_policy_open ON agent_decisions
  (organization, review_policy_ref) WHERE status = 'open' AND review_policy_ref IS NOT NULL;

-- Everything that happened to a decision, in order.
CREATE TABLE agent_decision_records (
  id uuid PRIMARY KEY,
  decision_id uuid NOT NULL,
  organization text NOT NULL,
  action text NOT NULL,            -- opened | reminded | escalated | reassigned | refused | closed
  actor text NOT NULL,             -- authenticated person, service or timer
  review_policy_ref text,
  review_policy_version text,
  review_evidence_ref uuid,
  CHECK ((review_policy_ref IS NULL) = (review_policy_version IS NULL)),
  CHECK (review_evidence_ref IS NULL OR review_policy_ref IS NOT NULL),
  detail_ref uuid,
  reviewed_version uuid,
  effective_version uuid NOT NULL,
  position bigint NOT NULL,
  UNIQUE (organization, decision_id, position),
  FOREIGN KEY (organization, decision_id) REFERENCES agent_decisions (organization, id),
  at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE agent_timers (
  id uuid PRIMARY KEY,
  organization text NOT NULL,
  run_id uuid,                  -- a schedule may precede run creation
  decision_id uuid,
  decision_version uuid,          -- the version for which this timer was scheduled
  CHECK ((decision_id IS NULL) = (decision_version IS NULL)),
  action text NOT NULL,            -- remind | escalate | deny | answer_default | wake_run | poll_task
  detail_ref uuid,
  FOREIGN KEY (organization, run_id) REFERENCES agent_runs (organization, id),
  FOREIGN KEY (organization, decision_id) REFERENCES agent_decisions (organization, id),
  FOREIGN KEY (organization, decision_id, run_id)
    REFERENCES agent_decisions (organization, id, run_id),
  fire_at timestamptz NOT NULL,
  fired_at timestamptz,
  outcome text
);
CREATE INDEX agent_timers_due ON agent_timers (fire_at) WHERE fired_at IS NULL;

CREATE FUNCTION agent_preserve_fact() RETURNS trigger
LANGUAGE plpgsql AS $guard$
BEGIN
  RAISE EXCEPTION 'Historical records are immutable' USING ERRCODE = 'check_violation';
END
$guard$;

CREATE TRIGGER agent_action_revisions_preserve
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_action_revisions
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_decision_records_preserve
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_decision_records
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- The open row can evolve as authority changes. A closed row remains a
-- historical fact even when a later proposal uses the same action identity.
CREATE TRIGGER agent_preserve_closed_decision
  BEFORE UPDATE OR DELETE ON agent_decisions
  FOR EACH ROW WHEN (OLD.status = 'closed') EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_preserve_decisions
  BEFORE TRUNCATE ON agent_decisions
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

ALTER TABLE agent_action_revisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_action_revisions FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_action_revisions
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

ALTER TABLE agent_decisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_decisions FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_decisions
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

ALTER TABLE agent_decision_records ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_decision_records FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_decision_records
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

ALTER TABLE agent_timers ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_timers FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_timers
  USING (
    organization = NULLIF(current_setting('dream_agent.organization', true), '')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope', true) = 'runtime')
  );

UPDATE agent_schema_version SET version = 2;

--- migration:down
DROP TABLE agent_timers, agent_decision_records, agent_decisions, agent_action_revisions;
DROP FUNCTION agent_preserve_fact();
UPDATE agent_schema_version SET version = 1;

--- migration:end
