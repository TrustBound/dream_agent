--- migration:up
-- Consume only the committed dispatcher's run wake, in the same transaction
-- that moves its bound subscriber from ready to running.
CREATE FUNCTION agent_resume_delivery(
  tenant text, delivery_key uuid, member uuid, worker uuid, claim bigint,
  expected_version uuid, next_version uuid
) RETURNS agent_runs LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  selected agent_runs;
BEGIN
  selected := agent_lock_worker(tenant,member,worker,claim);
  IF selected.status<>'ready' OR selected.run_version IS DISTINCT FROM expected_version
     OR NOT EXISTS (
       SELECT FROM agent_deliveries d
        WHERE d.organization=tenant AND d.id=delivery_key AND d.status='started'
          AND d.message_id=selected.caused_by_message AND d.run_id=member
          AND d.agent_ref=selected.agent_ref AND d.session_id=selected.session_id
     ) THEN
    RAISE EXCEPTION 'Delivery binding changed' USING ERRCODE='55000';
  END IF;
  UPDATE agent_wakeups w SET disposition='consumed'
    FROM agent_work_receipts r
    WHERE (w.organization,w.trigger_id,w.target_id,w.root_run_id,w.claimed_generation)=
          (tenant,delivery_key,member,selected.root_run_id,claim)
      AND w.cause='delivery_run' AND w.disposition='claimed'
      AND (r.organization,r.trigger_id,r.target_id,r.root_run_id,r.claimed_generation)=
          (w.organization,w.trigger_id,w.target_id,w.root_run_id,w.claimed_generation)
      AND r.worker=agent_resume_delivery.worker AND r.run_version=expected_version
      AND r.checked_in IS DISTINCT FROM pg_current_xact_id();
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No committed delivery claim' USING ERRCODE='55000';
  END IF;
  PERFORM agent_resume_member(tenant,member,worker,claim,expected_version,next_version);
  RETURN agent_lock_worker(tenant,member,worker,claim);
END
$body$;
UPDATE agent_schema_version SET version = 83;

--- migration:down
DROP FUNCTION agent_resume_delivery(text,uuid,uuid,uuid,bigint,uuid,uuid);
UPDATE agent_schema_version SET version = 82;

--- migration:end
