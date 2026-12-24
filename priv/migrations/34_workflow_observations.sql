--- migration:up
-- An observation belongs to the same named journal position as a child
-- group. Keep original timer, decision and action links after removal of
-- the request and answer bodies. Never regenerate a sampled observation.
ALTER TABLE agent_timers ADD CONSTRAINT agent_workflow_timer_binding
  UNIQUE (organization,id,run_id);

CREATE TABLE agent_workflow_observations (
  organization text NOT NULL,
  run_id uuid NOT NULL,
  session_id uuid NOT NULL,
  sequence bigint NOT NULL,
  kind text NOT NULL CHECK (kind IN ('clock','random','delay','question','tool')),
  sample_ref uuid,
  timer_id uuid,
  wake_at timestamptz,
  decision_id uuid,
  tool_ref uuid,
  action_ref uuid,
  revision uuid,
  PRIMARY KEY (organization,session_id,sequence),
  UNIQUE (organization,timer_id),
  UNIQUE (organization,decision_id),
  CHECK ((kind IN ('clock','random')) = (sample_ref IS NOT NULL)),
  CHECK ((kind='delay') = (timer_id IS NOT NULL)),
  CHECK ((kind='delay') = (wake_at IS NOT NULL)),
  CHECK ((kind='question') = (decision_id IS NOT NULL)),
  CHECK ((kind='tool') = (tool_ref IS NOT NULL)),
  CHECK ((kind='tool') = (action_ref IS NOT NULL)),
  CHECK ((kind='tool') = (revision IS NOT NULL)),
  FOREIGN KEY (organization,session_id,sequence,run_id)
    REFERENCES agent_steps(organization,session_id,sequence,run_id),
  FOREIGN KEY (organization,timer_id,run_id)
    REFERENCES agent_timers(organization,id,run_id),
  FOREIGN KEY (organization,decision_id,run_id)
    REFERENCES agent_decisions(organization,id,run_id),
  FOREIGN KEY (organization,action_ref,revision)
    REFERENCES agent_action_revisions
);
ALTER TABLE agent_workflow_observations ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_workflow_observations FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_workflow_observations
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );
CREATE TRIGGER agent_workflow_observations_preserve
  BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_workflow_observations
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

CREATE TYPE agent_observation AS (
  kind text, sample_ref uuid, timer_id uuid, decision_id uuid,
  tool_ref uuid, action_ref uuid, revision uuid
);

-- Supply the current run version after any decision opening in this same
-- transaction. A second contender rolls back its whole admission at the
-- unique workflow key. Dispatch tools only after commit acknowledgement.
CREATE FUNCTION agent_start_workflow_observation(
  tenant text, member uuid, worker uuid, claim bigint, expected_version uuid,
  workflow_identity text, request_ref uuid, observed agent_observation
) RETURNS agent_steps LANGUAGE plpgsql AS $body$
DECLARE
  current_run agent_runs;
  step agent_steps;
  deadline timestamptz;
BEGIN
  current_run := agent_lock_worker(tenant,member,worker,claim);
  IF current_run.run_version IS DISTINCT FROM expected_version THEN
    RAISE EXCEPTION 'Workflow version changed' USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF workflow_identity IS NULL OR request_ref IS NULL THEN
    RAISE EXCEPTION 'Workflow observation needs a key and request' USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF observed.kind='delay' THEN
    SELECT fire_at INTO deadline FROM agent_timers WHERE organization=tenant AND id=observed.timer_id AND run_id=member
      AND action='wake_run' AND decision_id IS NULL AND fired_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Workflow wait needs its pending run timer' USING ERRCODE = 'check_violation';
    END IF;
  ELSIF observed.kind='question' THEN
    PERFORM 1 FROM agent_decisions WHERE organization=tenant AND id=observed.decision_id
      AND run_id=member AND kind='question' AND subject_ref=request_ref AND status='open' AND action_ref IS NULL FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Workflow question needs its open decision' USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  step := agent_start_step(tenant,member,worker,claim,'workflow_step',NULL,
    workflow_identity,request_ref,'{}');
  INSERT INTO agent_workflow_observations(organization,run_id,session_id,sequence,kind,
    sample_ref,timer_id,wake_at,decision_id,tool_ref,action_ref,revision)
  VALUES(tenant,member,step.session_id,step.sequence,observed.kind,observed.sample_ref,
    observed.timer_id,deadline,observed.decision_id,observed.tool_ref,observed.action_ref,observed.revision);
  RETURN step;
END
$body$;
-- A resumed observation cannot replace the committed sample on completion.
CREATE FUNCTION agent_check_workflow_sample() RETURNS trigger LANGUAGE plpgsql AS $body$
BEGIN
  IF EXISTS(SELECT FROM agent_workflow_observations o
    WHERE (o.organization,o.session_id,o.sequence)=(NEW.organization,NEW.session_id,NEW.sequence)
      AND o.sample_ref IS NOT NULL AND o.sample_ref IS DISTINCT FROM NEW.result_ref) THEN
    RAISE EXCEPTION 'Observation completion must use the original sample' USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_workflow_sample BEFORE UPDATE OF state ON agent_steps
  FOR EACH ROW WHEN (NEW.kind='workflow_step' AND NEW.state='finished')
  EXECUTE FUNCTION agent_check_workflow_sample();
UPDATE agent_schema_version SET version=34;

--- migration:down
DROP TRIGGER agent_workflow_sample ON agent_steps;
DROP FUNCTION agent_check_workflow_sample();
DROP FUNCTION agent_start_workflow_observation(text,uuid,uuid,bigint,uuid,text,uuid,agent_observation);
DROP TYPE agent_observation;
DROP TABLE agent_workflow_observations;
ALTER TABLE agent_timers DROP CONSTRAINT agent_workflow_timer_binding;
UPDATE agent_schema_version SET version=33;

--- migration:end
