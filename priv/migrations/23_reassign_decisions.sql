--- migration:up
-- Preserve both sides of every accepted change. For a refusal the target
-- is only a request. The effective version remains unchanged.
ALTER TABLE agent_decision_records
  ADD COLUMN previous_assignee text,
  ADD COLUMN requested_assignee text;

CREATE TYPE agent_reassignment AS (
  decision_id uuid, reviewed_version uuid, action_ref uuid, revision uuid,
  assignee text, reason_ref uuid
);

-- Bind the authenticated actor, exact destination, reason and original
-- assignment to the current authority check. A target is never a grant.
CREATE TYPE agent_reassignment_authority AS (
  checked_in xid8, actor agent_respondent, request agent_reassignment,
  authority_ref uuid, effective_version uuid, current_assignee text,
  reviewer_role text, policy_ref text, policy_version text, verdict text
);

CREATE FUNCTION agent_reassignment_refusal(
  pending agent_decisions, caller agent_respondent, change agent_reassignment,
  basis agent_reassignment_authority
) RETURNS text LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  IF caller.submitter IS NULL OR caller.organization IS DISTINCT FROM pending.organization
      OR basis.checked_in IS DISTINCT FROM pg_current_xact_id()
      OR basis.actor IS DISTINCT FROM caller OR basis.request IS DISTINCT FROM change
      OR basis.authority_ref IS NULL THEN
    RETURN 'authority_unavailable';
  END IF;
  IF pending.status='closed' THEN RETURN 'closed'; END IF;
  IF (basis.effective_version,basis.current_assignee,basis.reviewer_role,basis.policy_ref,basis.policy_version)
      IS DISTINCT FROM (pending.version,pending.assigned_to,pending.answered_by_role,
        pending.review_policy_ref,pending.review_policy_version)
      OR (change.reviewed_version,change.action_ref,change.revision)
      IS DISTINCT FROM (pending.version,pending.action_ref,pending.revision) THEN
    RETURN 'changed';
  END IF;
  IF basis.verdict IS DISTINCT FROM 'allow' THEN RETURN 'authority_refused'; END IF;
  IF change.assignee IS NULL OR change.reason_ref IS NULL THEN RETURN 'incomplete_reassignment'; END IF;
  RETURN NULL;
END
$body$;

-- Only a trusted writer can resolve the authenticated caller's authority
-- and the intended reviewer under the current policy. Keep both sources
-- valid through commit. This never accepts or grants an approval.
CREATE FUNCTION agent_reassign_decision(
  caller agent_respondent, change agent_reassignment, basis agent_reassignment_authority,
  next_version uuid, schedule agent_decision_timer[], event_key uuid
) RETURNS agent_decision_records LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  tenant text := caller.organization;
  pending agent_decisions;
  previous text;
  refused text;
  observed timestamptz;
  next_position bigint;
  fact agent_decision_records;
  opening agent_decision_records;
  original_feed uuid;
BEGIN
  pending := agent_lock_decision(tenant,change.decision_id);
  previous := pending.assigned_to;
  refused := agent_reassignment_refusal(pending,caller,change,basis);
  observed := clock_timestamp();
  IF refused IS NULL THEN
    IF next_version IS NULL OR next_version=pending.version OR schedule IS NULL
        OR EXISTS (SELECT FROM agent_decision_records h
          WHERE h.organization=tenant AND h.decision_id=pending.id AND h.effective_version=next_version) THEN
      RAISE EXCEPTION 'Supply a fresh decision version and the applicable schedule'
        USING ERRCODE='invalid_parameter_value';
    END IF;
    UPDATE agent_decisions SET assigned_to=change.assignee,version=next_version
      WHERE organization=tenant AND id=pending.id AND status='open' AND version=change.reviewed_version
      RETURNING * INTO STRICT pending;
    INSERT INTO agent_timers(organization,id,run_id,decision_id,decision_version,action,detail_ref,fire_at)
      SELECT tenant,t.id,pending.run_id,pending.id,pending.version,t.action,t.detail_ref,t.fire_at
        FROM unnest(schedule) t;
  END IF;

  SELECT coalesce(max(position),0)+1 INTO next_position FROM agent_decision_records
    WHERE organization=tenant AND decision_id=pending.id;
  INSERT INTO agent_decision_records(organization,id,decision_id,action,actor,review_policy_ref,
      review_policy_version,detail_ref,reviewed_version,effective_version,position,at,
      requested_action_ref,requested_revision,authority_ref,refusal,previous_assignee,requested_assignee)
    VALUES(tenant,event_key,pending.id,CASE WHEN refused IS NULL THEN 'reassigned' ELSE 'refused' END,
      caller.submitter,pending.review_policy_ref,pending.review_policy_version,change.reason_ref,
      change.reviewed_version,pending.version,next_position,observed,change.action_ref,change.revision,
      CASE WHEN refused IS DISTINCT FROM 'authority_unavailable' THEN basis.authority_ref END,
      refused,previous,change.assignee)
    RETURNING * INTO fact;
  INSERT INTO agent_audit(organization,id,run_id,actor,authority_agent_ref,agent_refs,event,target,outcome,detail_ref,at)
    VALUES(tenant,event_key,pending.run_id,caller.submitter,caller.authority_agent_ref,caller.agent_refs,
      'decision.'||fact.action,pending.id::text,coalesce(refused,'reassigned'),fact.authority_ref,observed);
  IF refused IS NOT NULL THEN RETURN fact; END IF;

  SELECT h.* INTO STRICT opening FROM agent_decision_records h
    WHERE (h.organization,h.decision_id,h.action,h.opened_run_id)=(tenant,pending.id,'opened',pending.run_id);
  SELECT f.id INTO STRICT original_feed FROM agent_feed_entries e
    JOIN agent_feeds f ON (f.organization,f.id,f.root_run_id)=(e.organization,e.feed_id,e.root_run_id)
    WHERE (e.organization,e.event_id,e.run_id,e.root_run_id)=(tenant,opening.id,pending.run_id,pending.root_run_id)
    FOR UPDATE OF f;
  SELECT coalesce(max(position),0)+1 INTO next_position FROM agent_feed_entries
    WHERE organization=tenant AND feed_id=original_feed;
  INSERT INTO agent_feed_entries(organization,feed_id,position,event_id,root_run_id,
      run_id,session_id,step_sequence,event,visibility,provenance_ref,at)
    VALUES(tenant,original_feed,next_position,event_key,pending.root_run_id,pending.run_id,
      opening.opened_session_id,opening.opened_step,'decision.reassigned','public',pending.id,observed);
  RETURN fact;
END
$body$;

UPDATE agent_schema_version SET version = 23;

--- migration:down
DROP FUNCTION agent_reassign_decision(agent_respondent,agent_reassignment,agent_reassignment_authority,
  uuid,agent_decision_timer[],uuid);
DROP FUNCTION agent_reassignment_refusal(agent_decisions,agent_respondent,agent_reassignment,agent_reassignment_authority);
DROP TYPE agent_reassignment_authority,agent_reassignment;
ALTER TABLE agent_decision_records DROP COLUMN previous_assignee, DROP COLUMN requested_assignee;
UPDATE agent_schema_version SET version = 22;

--- migration:end
