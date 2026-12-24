--- migration:up
-- Keep pre-upgrade events unchanged. An answer saved under this schema
-- must commit before it can satisfy the original decision step.
ALTER TABLE agent_decision_records ADD COLUMN recorded_transaction xid8;
ALTER TABLE agent_decision_records ALTER COLUMN recorded_transaction SET DEFAULT pg_current_xact_id();

-- The trusted driver selects an eligible input under session order and
-- checks the run's other waits in the same transaction. No dispatch here.
CREATE FUNCTION agent_take_decision_answer(
  tenant text, member uuid, worker uuid, claim bigint, expected_version uuid,
  next_version uuid, trigger_key uuid, other_waits_clear boolean
) RETURNS agent_decisions LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  selected agent_runs;
  answer agent_decisions;
  opening_position bigint;
  can_resume boolean;
BEGIN
  selected := agent_lock_worker(tenant,member,worker,claim);
  -- The immutable closure identifies the decision, and its opening identifies
  -- the step. A caller-supplied provider call ID cannot establish either link.
  SELECT d.* INTO answer FROM agent_wakeups w
    JOIN agent_decision_records c ON (c.organization,c.id)=(w.organization,w.trigger_id)
    JOIN agent_decisions d ON (d.organization,d.id,d.run_id,d.root_run_id,d.version)=
      (c.organization,c.decision_id,w.target_id,w.root_run_id,c.effective_version)
    WHERE (w.organization,w.trigger_id,w.target_id,w.root_run_id,w.cause)=
      (tenant,trigger_key,member,selected.root_run_id,'decision.closed')
      AND w.disposition IN ('ready','claimed')
      AND c.action='closed' AND c.recorded_transaction IS DISTINCT FROM pg_current_xact_id()
      AND d.status='closed' AND d.outcome=c.requested_outcome
      AND (d.action_ref,d.revision) IS NOT DISTINCT FROM (c.effective_action_ref,c.effective_revision)
      AND coalesce(d.reason_ref,d.answer_ref) IS NOT DISTINCT FROM c.detail_ref
    FOR UPDATE OF d,w;
  IF NOT FOUND THEN RETURN NULL; END IF;

  SELECT s.sequence INTO opening_position FROM agent_decision_records h
    JOIN agent_steps s ON (s.organization,s.session_id,s.sequence,s.run_id)=
      (h.organization,h.opened_session_id,h.opened_step,h.opened_run_id)
    WHERE (h.organization,h.decision_id,h.action,h.opened_run_id,h.opened_session_id)=
      (tenant,answer.id,'opened',member,selected.session_id)
      AND s.kind='decision' AND s.state='started'
    FOR UPDATE OF s;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF selected.run_version IS DISTINCT FROM expected_version OR next_version IS NULL
      OR next_version=expected_version OR other_waits_clear IS NULL THEN
    RAISE EXCEPTION 'Check run version, successor and remaining waits before consumption'
      USING ERRCODE='object_not_in_prerequisite_state';
  END IF;

  PERFORM agent_finish_step(tenant,member,worker,claim,opening_position,
    coalesce(answer.answer_ref,answer.reason_ref),'{}','{}','{}','{}');
  can_resume := selected.status='waiting' AND other_waits_clear AND NOT EXISTS (
    SELECT FROM agent_steps s
    WHERE (s.organization,s.session_id,s.run_id)=(tenant,selected.session_id,member)
      AND s.kind='decision' AND s.state='started'
  );
  IF can_resume AND selected.driver='automatic' THEN
    PERFORM agent_resume_member(tenant,member,worker,claim,expected_version,next_version);
  ELSE
    PERFORM agent_lock_worker(tenant,member,worker,claim);
    UPDATE agent_runs SET status=CASE WHEN can_resume THEN 'ready' ELSE status END,
      run_version=next_version WHERE organization=tenant AND id=member;
  END IF;
  UPDATE agent_wakeups SET disposition='consumed',claimed_generation=claim
    WHERE (organization,trigger_id,target_id)=(tenant,trigger_key,member);
  RETURN answer;
END
$body$;

UPDATE agent_schema_version SET version = 21;

--- migration:down
DROP FUNCTION agent_take_decision_answer(text,uuid,uuid,bigint,uuid,uuid,uuid,boolean);
ALTER TABLE agent_decision_records DROP COLUMN recorded_transaction;
UPDATE agent_schema_version SET version = 20;

--- migration:end
