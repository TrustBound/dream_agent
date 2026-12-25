--- migration:up
-- The trusted command adapter authorizes the caller and holds capacity in
-- this transaction. Commit the step journal entry before dispatch.
CREATE FUNCTION agent_claim_manual_step(
  tenant text, member uuid, worker uuid, claim bigint,
  expected_version uuid, next_version uuid, expected_agent uuid, expected_definition text
) RETURNS agent_runs LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  selected agent_runs;
BEGIN
  selected := agent_lock_worker(tenant,member,worker,claim);
  IF selected.driver<>'manual' OR selected.status NOT IN ('ready','running')
    OR (selected.run_version,selected.agent_ref,selected.definition_version)
         IS DISTINCT FROM (expected_version,expected_agent,expected_definition)
    OR next_version IS NULL OR next_version=expected_version THEN
    RETURN NULL;
  END IF;
  IF selected.status='ready' THEN
    PERFORM agent_resume_member(tenant,member,worker,claim,expected_version,next_version);
    -- A resolved question has already consumed its own answer. Only an
    -- initial start can still have a run_start wake for this exact version.
    UPDATE agent_wakeups w SET disposition='consumed',claimed_generation=claim
      WHERE (w.organization,w.trigger_id,w.target_id,w.root_run_id)=
        (tenant,expected_version,member,selected.root_run_id)
        AND w.cause='run_start' AND w.disposition IN ('ready','claimed');
  ELSE
    UPDATE agent_runs SET run_version=next_version WHERE organization=tenant AND id=member;
  END IF;
  RETURN agent_lock_worker(tenant,member,worker,claim);
END
$body$;
UPDATE agent_schema_version SET version = 90;

--- migration:down
DROP FUNCTION agent_claim_manual_step(text,uuid,uuid,bigint,uuid,uuid,uuid,text);
UPDATE agent_schema_version SET version = 89;

--- migration:end
