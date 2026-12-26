--- migration:up
-- The handle body contains the exact remote ID. The attempt pins the
-- original tool step, action revision and session independently of workers.
CREATE TABLE agent_mcp_tasks (
  organization text NOT NULL,
  attempt_id uuid NOT NULL,
  server_ref uuid NOT NULL,
  tool_ref uuid NOT NULL,
  handle_ref uuid NOT NULL,
  PRIMARY KEY (organization,attempt_id),
  UNIQUE (organization,handle_ref),
  FOREIGN KEY (organization,attempt_id) REFERENCES agent_action_attempts,
  FOREIGN KEY (organization,handle_ref) REFERENCES agent_content_records
);
CREATE TABLE agent_mcp_task_history (
  organization text NOT NULL,
  attempt_id uuid NOT NULL,
  observation_ref uuid NOT NULL,
  previous_ref uuid,
  next_step text NOT NULL CHECK(next_step IN ('poll','manual','input','finished')),
  timer_id uuid UNIQUE REFERENCES agent_timers(id),
  PRIMARY KEY(organization,attempt_id,observation_ref),
  UNIQUE(organization,observation_ref),
  UNIQUE(organization,attempt_id,previous_ref),
  CHECK((next_step='poll')=(timer_id IS NOT NULL)),
  FOREIGN KEY(organization,attempt_id) REFERENCES agent_mcp_tasks,
  FOREIGN KEY(organization,attempt_id,previous_ref) REFERENCES agent_mcp_task_history,
  FOREIGN KEY(organization,observation_ref) REFERENCES agent_content_records
);
CREATE UNIQUE INDEX agent_task_seed ON agent_mcp_task_history(organization,attempt_id)
  WHERE previous_ref IS NULL;
ALTER TABLE agent_mcp_tasks ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_mcp_tasks FORCE ROW LEVEL SECURITY;
ALTER TABLE agent_mcp_task_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_mcp_task_history FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_mcp_tasks USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE POLICY organization_wall ON agent_mcp_task_history USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_hold_task BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_mcp_tasks FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_hold_task_history BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_mcp_task_history FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

CREATE TYPE agent_mcp_observation AS (
  observation_ref uuid, previous_ref uuid, next_step text, timer_id uuid, due_at timestamptz
);

-- The adapter supplies a correlated reply and private content under current
-- authority. Reuse the committed observation identity after a lost reply.
CREATE FUNCTION agent_save_mcp_task(
  member uuid, worker uuid, claim bigint, expected_version uuid,
  task agent_mcp_tasks, item agent_mcp_observation
) RETURNS agent_mcp_task_history LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  original agent_action_attempts;
  existing agent_mcp_tasks;
  prior agent_mcp_task_history;
  stored agent_mcp_task_history;
  tenant text := task.organization;
BEGIN
  PERFORM agent_check_scope_role();
  original := agent_lock_input_attempt(tenant,member,worker,claim,expected_version,task.attempt_id);
  IF EXISTS(SELECT FROM agent_run_controls WHERE organization=tenant AND run_id=member
    AND cancellation_step>original.sequence) THEN
    RAISE EXCEPTION 'Interrupted task requires evidence handling' USING ERRCODE='55000';
  END IF;
  IF (item.timer_id IS NULL)<>(item.due_at IS NULL)
    OR (item.next_step='poll') IS DISTINCT FROM (item.timer_id IS NOT NULL) THEN
    RAISE EXCEPTION 'Inconsistent task timer' USING ERRCODE='22023';
  END IF;
  PERFORM FROM agent_content_bodies WHERE organization=tenant AND reference=task.handle_ref FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Missing task handle' USING ERRCODE='55000'; END IF;
  PERFORM FROM agent_content_bodies WHERE organization=tenant AND reference=item.observation_ref FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Missing task state' USING ERRCODE='55000'; END IF;
  SELECT * INTO existing FROM agent_mcp_tasks WHERE organization=tenant AND attempt_id=task.attempt_id;
  IF FOUND THEN
    IF existing IS DISTINCT FROM task THEN
      RAISE EXCEPTION 'Different task binding' USING ERRCODE='55000';
    END IF;
  ELSIF item.previous_ref IS NULL THEN
    INSERT INTO agent_mcp_tasks SELECT task.*;
  ELSE
    RAISE EXCEPTION 'Unknown task' USING ERRCODE='55000';
  END IF;
  SELECT * INTO stored FROM agent_mcp_task_history
    WHERE organization=tenant AND attempt_id=task.attempt_id AND observation_ref=item.observation_ref;
  IF FOUND THEN
    IF (stored.previous_ref,stored.next_step,stored.timer_id) IS DISTINCT FROM
       (item.previous_ref,item.next_step,item.timer_id)
       OR (item.timer_id IS NOT NULL AND NOT EXISTS (SELECT FROM agent_timers
          WHERE organization=tenant AND id=item.timer_id AND fire_at=item.due_at
            AND run_id=member AND action='poll_task' AND detail_ref=item.observation_ref))
       OR EXISTS (SELECT FROM agent_mcp_task_history WHERE organization=tenant
          AND attempt_id=task.attempt_id AND previous_ref=stored.observation_ref) THEN
      RAISE EXCEPTION 'Conflicting or stale task observation' USING ERRCODE='55000';
    END IF;
    RETURN stored;
  END IF;
  IF item.previous_ref IS NOT NULL THEN
    SELECT * INTO prior FROM agent_mcp_task_history
      WHERE organization=tenant AND attempt_id=task.attempt_id AND observation_ref=item.previous_ref;
    IF NOT FOUND OR prior.next_step='finished' THEN
      RAISE EXCEPTION 'Expected a pending task' USING ERRCODE='55000';
    END IF;
    IF prior.timer_id IS NOT NULL THEN
      UPDATE agent_timers SET fired_at=clock_timestamp(),outcome='superseded'
        WHERE organization=tenant AND id=prior.timer_id AND fired_at IS NULL;
    END IF;
  END IF;
  IF item.timer_id IS NOT NULL THEN
    INSERT INTO agent_timers(id,organization,run_id,action,detail_ref,fire_at)
      VALUES(item.timer_id,tenant,member,'poll_task',item.observation_ref,item.due_at);
  END IF;
  INSERT INTO agent_mcp_task_history VALUES(tenant,task.attempt_id,item.observation_ref,
    item.previous_ref,item.next_step,item.timer_id) RETURNING * INTO STRICT stored;
  RETURN stored;
END
$body$;

-- The trusted adapter verifies destination attribution. No live worker or
-- new run is necessary to retain and publish evidence for a cancelled action.
CREATE FUNCTION agent_save_late_mcp_task(
  task agent_mcp_tasks, item agent_action_evidence, feed_key uuid
) RETURNS agent_action_evidence LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  original agent_action_attempts;
  saved agent_action_evidence;
BEGIN
  PERFORM agent_check_scope_role();
  SELECT a.* INTO original FROM agent_action_attempts a
    JOIN agent_mcp_tasks t USING(organization,attempt_id)
    JOIN agent_run_controls c ON (c.organization,c.run_id)=(a.organization,a.run_id)
    WHERE t IS NOT DISTINCT FROM task AND c.cancellation_step>a.sequence
      AND (a.organization,a.attempt_id,a.action_ref,a.revision)=
          (item.organization,item.attempt_id,item.action_ref,item.revision)
      AND item.source_ref=t.server_ref;
  IF NOT FOUND THEN RAISE EXCEPTION 'Unrelated late task' USING ERRCODE='55000'; END IF;
  saved := agent_save_action_evidence(item);
  IF saved.attempt_id IS DISTINCT FROM task.attempt_id THEN
    RAISE EXCEPTION 'Unrelated evidence' USING ERRCODE='55000';
  END IF;
  INSERT INTO agent_tool_evidence VALUES(original.organization,original.run_id,original.session_id,
    original.sequence,original.action_ref,original.revision,saved.evidence_ref,saved.fact_ref,feed_key)
    ON CONFLICT (organization,receipt_id) DO NOTHING;
  IF NOT EXISTS(SELECT FROM agent_tool_evidence e WHERE
      (e.organization,e.receipt_id,e.feed_id,e.body_ref,e.run_id,e.session_id,
       e.sequence,e.action_ref,e.revision)=
      (original.organization,saved.evidence_ref,feed_key,saved.fact_ref,original.run_id,
       original.session_id,original.sequence,original.action_ref,original.revision)) THEN
    RAISE EXCEPTION 'Conflicting task receipt' USING ERRCODE='55000';
  END IF;
  RETURN saved;
END
$body$;
UPDATE agent_schema_version SET version=94;

--- migration:down
DROP FUNCTION agent_save_late_mcp_task(agent_mcp_tasks,agent_action_evidence,uuid);
DROP FUNCTION agent_save_mcp_task(uuid,uuid,bigint,uuid,agent_mcp_tasks,agent_mcp_observation);
DROP TYPE agent_mcp_observation;
DROP TABLE agent_mcp_task_history,agent_mcp_tasks;
UPDATE agent_schema_version SET version=93;
--- migration:end
