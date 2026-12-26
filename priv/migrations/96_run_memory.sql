--- migration:up
-- A memory exit must point at the finished step and carry the actual
-- run allowance. The generic exit recorder cannot manufacture this row.
ALTER TABLE agent_process_exits
  DROP CONSTRAINT agent_process_exits_ending_check,
  ADD COLUMN memory_words bigint,
  ADD CONSTRAINT agent_process_exits_ending_check CHECK (
    (ending IN ('parked','transferred','drained','crashed') AND memory_words IS NULL)
    OR (ending='memory' AND memory_words IS NOT NULL AND memory_words>0
        AND failure_sequence IS NOT NULL));

-- Like cancellation this is a local observation, with no external dispatch.
-- Commit the finished journal entry, exit and outcome as one fact.
CREATE FUNCTION agent_stop_run_memory(
  tenant text, member uuid, worker uuid, claim bigint, expected_version uuid,
  instance uuid, next_version uuid, words bigint
) RETURNS agent_runs LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  selected agent_runs;
  position_key bigint;
  changed timestamptz;
BEGIN
  selected := agent_lock_worker(tenant,member,worker,claim);
  IF selected.status<>'running' OR selected.run_version IS DISTINCT FROM expected_version
     OR next_version IS NULL OR next_version=expected_version
     OR selected.crash_count>=selected.crash_threshold
     OR NOT EXISTS (SELECT FROM agent_process_starts p
        WHERE (p.organization,p.run_id,p.process_id,p.owner_id,p.generation)
          =(tenant,member,instance,worker,claim))
     OR EXISTS (SELECT FROM agent_process_exits e
        WHERE (e.organization,e.run_id,e.process_id)=(tenant,member,instance)) THEN
    RAISE EXCEPTION 'No matching live run process' USING ERRCODE='55000';
  END IF;
  -- The harness cancels live descendants under current authority first,
  -- in this transaction. Do not impersonate a reviewer or lose a wait.
  IF EXISTS (WITH RECURSIVE children(id) AS (
      SELECT id FROM agent_runs WHERE organization=tenant AND parent_run_id=member
      UNION SELECT r.id FROM agent_runs r JOIN children c ON r.parent_run_id=c.id
        WHERE r.organization=tenant
    ) SELECT FROM children c JOIN agent_runs r ON r.id=c.id
        WHERE r.organization=tenant AND r.status<>'finished')
    OR EXISTS (SELECT FROM agent_decisions WHERE organization=tenant
      AND run_id=member AND status='open') THEN
    RAISE EXCEPTION 'Resolve active dependents before stopping' USING ERRCODE='55000';
  END IF;
  PERFORM FROM agent_sessions WHERE organization=tenant AND id=selected.session_id FOR UPDATE;
  SELECT coalesce(max(sequence),0)+1 INTO position_key FROM agent_steps
    WHERE organization=tenant AND session_id=selected.session_id;
  changed := clock_timestamp();
  INSERT INTO agent_steps(organization,session_id,sequence,run_id,definition_version,
    kind,state,started_at,finished_at)
    VALUES(tenant,selected.session_id,position_key,member,selected.definition_version,
      'run_finished','finished',changed,changed);
  INSERT INTO agent_process_exits(organization,run_id,process_id,generation,ending,
    session_id,failure_sequence,memory_words)
    VALUES(tenant,member,instance,claim,'memory',selected.session_id,position_key,words);
  UPDATE agent_runs SET status='finished',finished_at=changed,run_version=next_version,
    outcome=jsonb_build_object('status','stopped_at_limit','reason','memory','words',words)
    WHERE organization=tenant AND id=member RETURNING * INTO STRICT selected;
  IF NOT EXISTS (SELECT FROM agent_run_trees t
      WHERE t.organization=tenant AND t.root_run_id=selected.root_run_id
        AND t.owner=worker AND t.generation=claim AND t.lease_until>clock_timestamp()) THEN
    RAISE EXCEPTION 'Lost ownership during memory stop' USING ERRCODE='55000';
  END IF;
  RETURN selected;
END
$body$;

UPDATE agent_schema_version SET version=96;

--- migration:down
-- An existing memory stop prevents silently dropping its evidence.
DROP FUNCTION agent_stop_run_memory(text,uuid,uuid,bigint,uuid,uuid,uuid,bigint);
ALTER TABLE agent_process_exits
  DROP CONSTRAINT agent_process_exits_ending_check,
  ADD CONSTRAINT agent_process_exits_ending_check
    CHECK (ending IN ('parked','transferred','drained','crashed')),
  DROP COLUMN memory_words;
UPDATE agent_schema_version SET version=95;
--- migration:end
