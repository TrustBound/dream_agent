--- migration:up
-- A successful execution result does not assert that a goal was achieved.
-- Finish the previously committed terminal step under the original claim.
CREATE FUNCTION agent_complete_run(
  terminal agent_batch_finish, expected_version uuid, next_version uuid
) RETURNS agent_runs LANGUAGE plpgsql AS $body$
DECLARE
  selected agent_runs;
  completed agent_steps[];
BEGIN
  selected := agent_lock_worker(terminal.organization,terminal.run_id,terminal.worker,terminal.generation);
  IF selected.status <> 'running' OR selected.run_version IS DISTINCT FROM expected_version
     OR selected.crash_count >= selected.crash_threshold
     OR NOT EXISTS (SELECT FROM agent_steps s
       WHERE s.organization=selected.organization AND s.run_id=selected.id
         AND s.session_id=selected.session_id AND s.sequence=terminal.sequence
         AND s.kind='run_finished' AND s.state='started') THEN
    RAISE EXCEPTION 'No matching terminal step' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;

  SELECT b.finished INTO STRICT completed FROM agent_flush_journal('{}',ARRAY[terminal]) b;
  UPDATE agent_runs SET status='finished',finished_at=(completed[1]).finished_at,
    run_version=next_version,
    outcome=jsonb_build_object('status','completed','output_ref',terminal.result_ref)
    WHERE organization=selected.organization AND id=selected.id RETURNING * INTO STRICT selected;

  -- The tree lock lasts through commit. Check time again after the status
  -- update, including any wait for version and definition history writes.
  IF NOT EXISTS (SELECT FROM agent_run_trees t
      WHERE t.organization=selected.organization AND t.root_run_id=selected.root_run_id
        AND t.owner=terminal.worker AND t.generation=terminal.generation
        AND t.lease_until>clock_timestamp()) THEN
    RAISE EXCEPTION 'Lost ownership during completion' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  RETURN selected;
END
$body$;

UPDATE agent_schema_version SET version = 46;

--- migration:down
DROP FUNCTION agent_complete_run(agent_batch_finish,uuid,uuid);
UPDATE agent_schema_version SET version = 45;

--- migration:end
