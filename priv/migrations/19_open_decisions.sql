--- migration:up
-- Older decisions retain their actual history. Do not infer an opening
-- assignment or the original journal position from a later decision row.
ALTER TABLE agent_decision_records
  ADD COLUMN opened_run_id uuid,
  ADD COLUMN opened_session_id uuid,
  ADD COLUMN opened_step bigint,
  ADD COLUMN opened_role text,
  ADD COLUMN opened_assignee text,
  ADD COLUMN opened_timeline_ref uuid,
  ADD FOREIGN KEY (organization,decision_id,opened_run_id)
    REFERENCES agent_decisions (organization,id,run_id),
  ADD FOREIGN KEY (organization,opened_session_id,opened_step,opened_run_id)
    REFERENCES agent_steps (organization,session_id,sequence,run_id),
  ADD UNIQUE (organization,opened_session_id,opened_step);

CREATE TYPE agent_decision_proposal AS (
  id uuid, version uuid, kind text, call_id text, subject_ref uuid,
  action_ref uuid, revision uuid, details_ref uuid,
  answered_by_role text, policy_ref text, policy_version text, assigned_to text, timeline_ref uuid
);
CREATE TYPE agent_decision_timer AS (
  id uuid, action text, detail_ref uuid, fire_at timestamptz
);
CREATE TYPE agent_opening_event AS (
  id uuid, feed_id uuid, actor text, authority_agent_ref uuid
);

-- Reopening a proposal can cite the same immutable action details.
-- No approval or answer transfers to the new decision.
CREATE FUNCTION agent_bind_proposal(tenant text, proposal agent_decision_proposal)
RETURNS void LANGUAGE plpgsql AS $body$
BEGIN
  IF proposal.action_ref IS NULL AND proposal.revision IS NULL AND proposal.details_ref IS NULL
     AND proposal.kind <> 'approval' THEN
    RETURN;
  END IF;
  IF proposal.action_ref IS NULL OR proposal.revision IS NULL OR proposal.details_ref IS NULL THEN
    RAISE EXCEPTION 'Incomplete action revision' USING ERRCODE = 'invalid_parameter_value';
  END IF;
  INSERT INTO agent_action_revisions(organization,action_ref,revision,details_ref)
    VALUES(tenant,proposal.action_ref,proposal.revision,proposal.details_ref)
    ON CONFLICT (organization,action_ref,revision) DO NOTHING;
  IF NOT EXISTS (SELECT FROM agent_action_revisions a WHERE a.organization=tenant
      AND a.action_ref=proposal.action_ref AND a.revision=proposal.revision
      AND a.details_ref=proposal.details_ref) THEN
    RAISE EXCEPTION 'The action revision already has different details' USING ERRCODE = 'check_violation';
  END IF;
END
$body$;

-- The trusted adapter resolves current authorization and the reviewer
-- binding inside the transaction. Derive the path and tree from the run.
CREATE FUNCTION agent_open_decision(
  tenant text, member uuid, worker uuid, claim bigint, expected_version uuid, next_version uuid,
  proposal agent_decision_proposal, schedule agent_decision_timer[], opening agent_opening_event
) RETURNS agent_decisions LANGUAGE plpgsql AS $body$
DECLARE
  current_run agent_runs;
  step agent_steps;
  pending agent_decisions;
  next_position bigint;
BEGIN
  current_run := agent_lock_worker(tenant,member,worker,claim);
  IF current_run.run_version IS DISTINCT FROM expected_version
     OR next_version IS NULL OR next_version=expected_version THEN
    RAISE EXCEPTION 'The decision needs the current run and a fresh version'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
  IF schedule IS NULL THEN
    RAISE EXCEPTION 'Supply the decision timeline, including an explicit empty schedule'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  PERFORM agent_bind_proposal(tenant,proposal);
  step := agent_start_step(tenant,member,worker,claim,'decision',proposal.call_id,
    NULL,proposal.subject_ref,'{}');
  INSERT INTO agent_decisions(organization,id,version,run_id,root_run_id,call_id,kind,
      subject_ref,action_ref,revision,asked_by,asked_by_refs,answered_by_role,
      review_policy_ref,review_policy_version,assigned_to,timeline_ref,status,opened_at)
    VALUES(tenant,proposal.id,proposal.version,member,current_run.root_run_id,proposal.call_id,
      proposal.kind,proposal.subject_ref,proposal.action_ref,proposal.revision,current_run.agent_path,
      current_run.agent_refs,proposal.answered_by_role,proposal.policy_ref,proposal.policy_version,
      proposal.assigned_to,proposal.timeline_ref,'open',step.started_at)
    RETURNING * INTO pending;
  INSERT INTO agent_timers(organization,id,run_id,decision_id,decision_version,action,detail_ref,fire_at)
    SELECT tenant,t.id,member,pending.id,pending.version,t.action,t.detail_ref,t.fire_at
      FROM unnest(schedule) t;
  INSERT INTO agent_decision_records(organization,id,decision_id,action,actor,review_policy_ref,
      review_policy_version,detail_ref,effective_version,position,at,opened_run_id,opened_session_id,
      opened_step,opened_role,opened_assignee,opened_timeline_ref)
    VALUES(tenant,opening.id,pending.id,'opened',opening.actor,pending.review_policy_ref,
      pending.review_policy_version,pending.subject_ref,pending.version,1,pending.opened_at,
      member,step.session_id,step.sequence,pending.answered_by_role,pending.assigned_to,pending.timeline_ref);
  INSERT INTO agent_audit(organization,id,run_id,actor,authority_agent_ref,agent_refs,
      event,target,outcome,detail_ref,at)
    VALUES(tenant,opening.id,member,opening.actor,opening.authority_agent_ref,pending.asked_by_refs,
      'decision.opened',pending.id::text,'open',pending.subject_ref,pending.opened_at);
  UPDATE agent_runs SET status='waiting',run_version=next_version
    WHERE organization=tenant AND id=member;
  PERFORM 1 FROM agent_feeds WHERE organization=tenant AND id=opening.feed_id
    AND root_run_id=current_run.root_run_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The feed does not belong to this tree' USING ERRCODE = 'foreign_key_violation';
  END IF;
  SELECT coalesce(max(position),0)+1 INTO next_position FROM agent_feed_entries
    WHERE organization=tenant AND feed_id=opening.feed_id;
  -- The public envelope identifies the decision. Its subject stays private.
  INSERT INTO agent_feed_entries(organization,feed_id,position,event_id,root_run_id,
      run_id,session_id,step_sequence,event,visibility,provenance_ref,at)
    VALUES(tenant,opening.feed_id,next_position,opening.id,pending.root_run_id,member,
      step.session_id,step.sequence,'decision.opened','public',pending.id,pending.opened_at);
  RETURN pending;
END
$body$;

UPDATE agent_schema_version SET version = 19;

--- migration:down
DROP FUNCTION agent_open_decision(text,uuid,uuid,bigint,uuid,uuid,
  agent_decision_proposal,agent_decision_timer[],agent_opening_event);
DROP FUNCTION agent_bind_proposal(text,agent_decision_proposal);
DROP TYPE agent_opening_event,agent_decision_timer,agent_decision_proposal;
ALTER TABLE agent_decision_records
  DROP COLUMN opened_timeline_ref,
  DROP COLUMN opened_assignee,
  DROP COLUMN opened_role,
  DROP COLUMN opened_step,
  DROP COLUMN opened_session_id,
  DROP COLUMN opened_run_id;
UPDATE agent_schema_version SET version = 18;

--- migration:end
