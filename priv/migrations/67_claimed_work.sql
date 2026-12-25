--- migration:up
-- A lookup recovers evidence only. The trusted adapter must hold the
-- capacity reservation and current authority in this transaction. Bind its
-- fresh evidence to the original receipt and the generation actually won.
CREATE FUNCTION agent_lock_claimed_work(original agent_work_admission, fresh agent_work_admission)
RETURNS agent_runs LANGUAGE plpgsql VOLATILE SECURITY INVOKER AS $body$
DECLARE
  receipt agent_work_receipts;
  current_run agent_runs;
BEGIN
  SELECT * INTO receipt FROM agent_load_work_receipt(original);
  IF NOT FOUND OR fresh.checked_in IS DISTINCT FROM pg_current_xact_id()
    OR fresh.eligible IS NOT TRUE OR
    (fresh.organization,fresh.worker,fresh.capacity_ref,fresh.tree_id,fresh.trigger_id,
     fresh.target_id,fresh.run_version,fresh.observed_generation) IS DISTINCT FROM
    (receipt.organization,receipt.worker,receipt.capacity_ref,receipt.root_run_id,receipt.trigger_id,
     receipt.target_id,receipt.run_version,receipt.claimed_generation) THEN
    RAISE EXCEPTION 'Current admission does not match the committed reservation' USING ERRCODE='55000';
  END IF;
  current_run := agent_lock_worker(receipt.organization,receipt.target_id,receipt.worker,
                                   receipt.claimed_generation);
  IF current_run.run_version IS DISTINCT FROM receipt.run_version OR
     current_run.root_run_id IS DISTINCT FROM receipt.root_run_id THEN
    RAISE EXCEPTION 'Run changed after admission' USING ERRCODE='55000';
  END IF;
  PERFORM FROM agent_wakeups w WHERE w.organization=receipt.organization
    AND w.trigger_id=receipt.trigger_id AND w.target_id=receipt.target_id
    AND w.root_run_id=receipt.root_run_id AND w.disposition='claimed'
    AND w.claimed_generation=receipt.claimed_generation FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Wake-up is no longer claimed by this generation' USING ERRCODE='55000';
  END IF;
  -- Recheck lease expiry after waiting on any of the preceding locks.
  RETURN agent_lock_worker(receipt.organization,receipt.target_id,receipt.worker,
                           receipt.claimed_generation);
END
$body$;
UPDATE agent_schema_version SET version=67;
--- migration:down
DROP FUNCTION agent_lock_claimed_work(agent_work_admission,agent_work_admission);
UPDATE agent_schema_version SET version=66;
--- migration:end
