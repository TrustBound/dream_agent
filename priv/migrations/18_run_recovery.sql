--- migration:up
-- Older runs have no recorded threshold. Supply it explicitly on the first
-- managed registration. Never infer it from supervisor restart intensity.
ALTER TABLE agent_runs ADD COLUMN crash_threshold integer CHECK (crash_threshold > 0);

CREATE TABLE agent_process_starts (
  organization text NOT NULL,
  run_id uuid NOT NULL,
  process_id uuid NOT NULL,
  owner_id uuid NOT NULL,
  generation bigint NOT NULL,
  PRIMARY KEY (organization,run_id,process_id),
  FOREIGN KEY (organization,run_id) REFERENCES agent_runs(organization,id)
);
CREATE TABLE agent_process_exits (
  organization text NOT NULL,
  run_id uuid NOT NULL,
  process_id uuid NOT NULL,
  generation bigint NOT NULL,
  ending text NOT NULL CHECK (ending IN ('parked','transferred','drained','crashed')),
  session_id uuid NOT NULL,
  failure_sequence bigint,
  PRIMARY KEY (organization,run_id,process_id),
  FOREIGN KEY (organization,run_id,process_id) REFERENCES agent_process_starts,
  FOREIGN KEY (organization,session_id,failure_sequence,run_id)
    REFERENCES agent_steps(organization,session_id,sequence,run_id)
);

ALTER TABLE agent_process_starts ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_process_starts FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_process_starts
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );
ALTER TABLE agent_process_exits ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_process_exits FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_process_exits
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );
CREATE TRIGGER agent_keep_process_starts
BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_process_starts
FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_keep_process_exits
BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_process_exits
FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- Record the process before allowing it to execute. A process can be replaced
-- without a change of tree owner. Use its own durable identity for accounting.
CREATE FUNCTION agent_register_process(
  tenant text, member uuid, worker uuid, claim bigint,
  expected_version uuid, instance uuid, threshold integer
) RETURNS void LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  selected agent_runs;
BEGIN
  selected := agent_lock_worker(tenant,member,worker,claim);
  IF threshold IS NULL OR threshold <= 0 THEN
    RAISE EXCEPTION 'Invalid run crash threshold' USING ERRCODE='invalid_parameter_value';
  END IF;
  IF selected.run_version IS DISTINCT FROM expected_version
     OR selected.crash_count >= threshold
     OR (selected.crash_threshold IS NOT NULL AND selected.crash_threshold <> threshold) THEN
    RAISE EXCEPTION 'Run or crash policy changed' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  IF selected.crash_threshold IS NULL THEN
    UPDATE agent_runs SET crash_threshold=threshold WHERE organization=tenant AND id=member;
  END IF;
  INSERT INTO agent_process_starts(organization,run_id,process_id,owner_id,generation)
    VALUES(tenant,member,instance,worker,claim);
END
$body$;

-- A clean ending must be saved before releasing the claim. A successor
-- may account for a confirmed unreleased death. An expired tree lease on
-- its own is not evidence of a crash in every member.
CREATE FUNCTION agent_record_process_exit(
  tenant text, member uuid, worker uuid, claim bigint,
  expected_version uuid, instance uuid, disposition text
) RETURNS agent_process_exits LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  selected agent_runs;
  original agent_process_starts;
  recorded agent_process_exits;
  terminal agent_steps;
BEGIN
  selected := agent_lock_worker(tenant,member,worker,claim);
  SELECT * INTO recorded FROM agent_process_exits e
    WHERE (e.organization,e.run_id,e.process_id)=(tenant,member,instance);
  IF FOUND THEN
    IF recorded.ending IS DISTINCT FROM disposition THEN
      RAISE EXCEPTION 'Process exit already recorded' USING ERRCODE='object_not_in_prerequisite_state';
    END IF;
    RETURN recorded;
  END IF;
  SELECT * INTO original FROM agent_process_starts p
    WHERE (p.organization,p.run_id,p.process_id)=(tenant,member,instance);
  IF NOT FOUND OR selected.run_version IS DISTINCT FROM expected_version
     OR selected.crash_threshold IS NULL OR selected.crash_count >= selected.crash_threshold
     OR (disposition <> 'crashed' AND (original.generation,original.owner_id) IS DISTINCT FROM (claim,worker)) THEN
    RAISE EXCEPTION 'No matching current process' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  IF disposition='crashed' THEN
    UPDATE agent_runs SET crash_count=crash_count+1 WHERE organization=tenant AND id=member
      RETURNING * INTO STRICT selected;
    IF selected.crash_count=selected.crash_threshold THEN
      terminal := agent_start_step(tenant,member,worker,claim,'run_finished',NULL,NULL,NULL,'{}');
    END IF;
  END IF;
  INSERT INTO agent_process_exits(organization,run_id,process_id,generation,ending,session_id,failure_sequence)
    VALUES(tenant,member,instance,claim,disposition,selected.session_id,terminal.sequence)
    RETURNING * INTO STRICT recorded;
  RETURN recorded;
END
$body$;

-- Finish the committed terminal start under the current claim, even after
-- another takeover. Preserve the caller's audit, feed and wake targets.
CREATE FUNCTION agent_finish_crash(
  tenant text, member uuid, worker uuid, claim bigint, expected_version uuid, next_version uuid,
  facts agent_audit_fact[], events agent_feed_fact[], targets agent_work_target[]
) RETURNS agent_runs LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  selected agent_runs;
  position bigint;
  terminal agent_steps;
BEGIN
  selected := agent_lock_worker(tenant,member,worker,claim);
  SELECT e.failure_sequence INTO position FROM agent_process_exits e
    WHERE e.organization=tenant AND e.run_id=member AND e.failure_sequence IS NOT NULL;
  IF NOT FOUND OR selected.crash_threshold IS NULL OR selected.crash_count<>selected.crash_threshold
     OR selected.run_version IS DISTINCT FROM expected_version THEN
    RAISE EXCEPTION 'No matching pending failure' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  terminal := agent_finish_step(tenant,member,worker,claim,position,NULL,'{}',facts,events,targets);
  UPDATE agent_runs SET status='finished',finished_at=terminal.finished_at,run_version=next_version,
    outcome=jsonb_build_object('status','failed','reason','crash_threshold_reached','count',selected.crash_count)
    WHERE organization=tenant AND id=member RETURNING * INTO STRICT selected;
  RETURN selected;
END
$body$;

-- Private recovery reads. Use one consistent transaction for the snapshot,
-- step rows and the adapter's authorization and effect evidence. Never
-- promote a queue candidate to eligible work without checking it first.
CREATE INDEX agent_recovery_targets ON agent_wakeups
  (organization,root_run_id,target_id) WHERE disposition IN ('ready','claimed');
CREATE INDEX agent_run_decisions ON agent_decisions(organization,run_id);
CREATE INDEX agent_run_timers ON agent_timers(organization,run_id) WHERE fired_at IS NULL;
CREATE INDEX agent_step_attempts ON agent_billable_attempts(organization,run_id,session_id,sequence);

CREATE FUNCTION agent_recovery_sources(tenant text, member uuid)
RETURNS TABLE(snapshot agent_runs, input_order text, decisions agent_decisions[],
              pending_timers agent_timers[], candidates agent_wakeups[])
LANGUAGE sql STABLE SECURITY INVOKER AS $body$
  SELECT r,s.input_order,
    ARRAY(SELECT d FROM agent_decisions d
      WHERE (d.organization,d.run_id)=(r.organization,r.id)
      ORDER BY d.opened_at,d.id),
    ARRAY(SELECT t FROM agent_timers t
      WHERE (t.organization,t.run_id)=(r.organization,r.id)
        AND t.fired_at IS NULL
        AND (t.decision_id IS NULL OR EXISTS(
          SELECT FROM agent_decisions d
            WHERE (d.organization,d.id,d.run_id,d.version)=
              (t.organization,t.decision_id,t.run_id,t.decision_version) AND d.status='open'))
      ORDER BY t.fire_at,t.id),
    ARRAY(SELECT w FROM agent_wakeups w
      WHERE (w.organization,w.root_run_id,w.target_id)=(r.organization,r.root_run_id,r.id)
        AND w.disposition IN ('ready','claimed')
      ORDER BY w.accepted_at,w.trigger_id)
    FROM agent_runs r JOIN agent_sessions s
      ON (s.organization,s.id)=(r.organization,r.session_id)
    WHERE r.organization=tenant AND r.id=member
$body$;

-- The order of attempts in a step is for stable lookup only. Use the original
-- session sequence for replay. Neither query calls an effect or takes a claim.
CREATE FUNCTION agent_recovery_journal(tenant text, member uuid, expected_version uuid)
RETURNS TABLE(step agent_steps, attempts uuid[], outstanding agent_exposure[])
LANGUAGE plpgsql STABLE SECURITY INVOKER AS $body$
DECLARE
  original agent_runs;
BEGIN
  SELECT r.* INTO original FROM agent_runs r
    WHERE r.organization=tenant AND r.id=member AND r.run_version=expected_version;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Run snapshot unavailable' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  RETURN QUERY
    SELECT s,
      ARRAY(SELECT a.attempt_id FROM agent_billable_attempts a
        WHERE (a.organization,a.run_id,a.session_id,a.sequence)=
          (s.organization,s.run_id,s.session_id,s.sequence)
        ORDER BY a.started_at,a.attempt_id),
      ARRAY(SELECT e FROM agent_billable_attempts a JOIN agent_exposure e
          ON (e.organization,e.attempt_id)=(a.organization,a.attempt_id)
        WHERE (a.organization,a.run_id,a.session_id,a.sequence)=
          (s.organization,s.run_id,s.session_id,s.sequence) AND e.settled_at IS NULL
        ORDER BY a.attempt_id,e.budget_id)
      FROM agent_steps s
      WHERE (s.organization,s.run_id,s.session_id)=(tenant,member,original.session_id)
      ORDER BY s.sequence;
END
$body$;

UPDATE agent_schema_version SET version = 18;

--- migration:down
DROP FUNCTION agent_recovery_journal(text,uuid,uuid);
DROP FUNCTION agent_recovery_sources(text,uuid);
DROP INDEX agent_step_attempts;
DROP INDEX agent_run_timers;
DROP INDEX agent_run_decisions;
DROP INDEX agent_recovery_targets;
DROP FUNCTION agent_finish_crash(text,uuid,uuid,bigint,uuid,uuid,agent_audit_fact[],agent_feed_fact[],agent_work_target[]);
DROP FUNCTION agent_record_process_exit(text,uuid,uuid,bigint,uuid,uuid,text);
DROP FUNCTION agent_register_process(text,uuid,uuid,bigint,uuid,uuid,integer);
DROP TABLE agent_process_exits,agent_process_starts;
ALTER TABLE agent_runs DROP COLUMN crash_threshold;
UPDATE agent_schema_version SET version = 17;

--- migration:end
