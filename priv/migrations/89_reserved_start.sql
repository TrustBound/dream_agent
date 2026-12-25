--- migration:up
-- Start only the initial automatic run behind this committed admission.
-- Delivery and answer wakes have their own binding and consumption rules.
CREATE FUNCTION agent_start_reserved_run(
  original agent_work_admission, fresh agent_work_admission, next_version uuid
) RETURNS agent_runs LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  selected agent_runs;
BEGIN
  selected := agent_lock_reserved_work(original,fresh);
  IF selected.driver <> 'automatic' OR selected.status <> 'ready'
     OR selected.caused_by_message IS NOT NULL
     OR selected.run_version IS DISTINCT FROM original.trigger_id
     OR next_version IS NULL OR next_version=selected.run_version THEN
    RAISE EXCEPTION 'Expected a fresh version for an automatic run start' USING ERRCODE='55000';
  END IF;
  UPDATE agent_wakeups w SET disposition='consumed'
    WHERE (w.organization,w.trigger_id,w.target_id,w.root_run_id,w.claimed_generation)=
      (selected.organization,original.trigger_id,selected.id,selected.root_run_id,fresh.observed_generation)
      AND w.cause='run_start' AND w.disposition='claimed';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No matching run start' USING ERRCODE='55000';
  END IF;
  PERFORM agent_resume_member(selected.organization,selected.id,fresh.worker,fresh.observed_generation,
                              selected.run_version,next_version);
  RETURN agent_lock_worker(selected.organization,selected.id,fresh.worker,fresh.observed_generation);
END
$body$;
UPDATE agent_schema_version SET version = 89;

--- migration:down
DROP FUNCTION agent_start_reserved_run(agent_work_admission,agent_work_admission,uuid);
UPDATE agent_schema_version SET version = 88;

--- migration:end
