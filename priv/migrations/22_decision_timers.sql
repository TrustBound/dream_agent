--- migration:up
-- A fresh snapshot after registration or restart. A candidate is not
-- permission to fire. A closed or replaced decision retires old candidates.
CREATE FUNCTION agent_pending_decision_timers(tenant text)
RETURNS SETOF agent_timers LANGUAGE sql STABLE SECURITY INVOKER AS $body$
  SELECT t.* FROM agent_timers t
    JOIN agent_decisions d ON (d.organization,d.id,d.version,d.run_id)=
      (t.organization,t.decision_id,t.decision_version,t.run_id)
    JOIN agent_runs r ON (r.organization,r.id)=(d.organization,d.run_id)
    WHERE t.organization=tenant AND t.fired_at IS NULL AND d.status='open' AND r.status<>'finished'
    ORDER BY t.fire_at,t.id
$body$;

-- The adapter resolves the original scheduled detail under lock. A new
-- version gets its own explicit schedule. Never rebind an old timer.
CREATE TYPE agent_timer_escalation AS (
  detail_ref uuid, next_version uuid, reviewer_role text, assignee text,
  schedule agent_decision_timer[]
);

ALTER TABLE agent_timers ADD CONSTRAINT agent_timer_binding
  UNIQUE (organization,decision_id,decision_version,id);
ALTER TABLE agent_decision_records
  ADD COLUMN timer_id uuid,
  ADD COLUMN timer_version uuid,
  ADD COLUMN escalated_role text,
  ADD COLUMN escalated_assignee text,
  ADD FOREIGN KEY (organization,decision_id,timer_version,timer_id)
    REFERENCES agent_timers(organization,decision_id,decision_version,id);

-- The trusted keeper supplies its clock sample and authenticated scope.
-- Lock in the same order as answers and cancellation, then check the
-- timer again. A null result makes no transition and consumes no work.
CREATE FUNCTION agent_fire_decision_timer(
  tenant text, timer_key uuid, observed timestamptz, event_key uuid,
  escalation agent_timer_escalation
) RETURNS agent_decision_records LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  decision_key uuid;
  pending agent_decisions;
  due agent_timers;
  event_action text;
  resolution text;
  actor_name text;
  fact agent_decision_records;
  opening agent_decision_records;
  original_feed uuid;
  next_position bigint;
BEGIN
  SELECT decision_id INTO decision_key FROM agent_timers
    WHERE organization=tenant AND id=timer_key AND fired_at IS NULL;
  IF decision_key IS NULL THEN RETURN NULL; END IF;
  pending := agent_lock_decision(tenant,decision_key);
  SELECT t.* INTO due FROM agent_timers t
    JOIN agent_runs r ON (r.organization,r.id)=(t.organization,t.run_id)
    WHERE (t.organization,t.id,t.run_id,t.decision_id,t.decision_version)=
      (tenant,timer_key,pending.run_id,pending.id,pending.version)
      AND t.fired_at IS NULL AND t.fire_at<=observed
      AND pending.status='open' AND r.status<>'finished'
    FOR UPDATE OF t;
  IF NOT FOUND THEN RETURN NULL; END IF;

  SELECT h.* INTO STRICT opening FROM agent_decision_records h
    WHERE (h.organization,h.decision_id,h.action,h.opened_run_id)=
      (tenant,pending.id,'opened',pending.run_id);
  actor_name := 'timer:'||due.id::text;
  IF due.action<>'escalate' AND escalation IS DISTINCT FROM NULL THEN
    RAISE EXCEPTION 'Only an escalation can change the reviewer' USING ERRCODE='invalid_parameter_value';
  END IF;
  CASE due.action
    WHEN 'remind' THEN
      event_action := 'reminded';
    WHEN 'escalate' THEN
      IF pending.answered_by_role IS NULL OR escalation.detail_ref IS NULL
          OR escalation.detail_ref IS DISTINCT FROM due.detail_ref
          OR escalation.reviewer_role IS NULL OR escalation.schedule IS NULL
          OR escalation.next_version IS NULL OR escalation.next_version=pending.version
          OR EXISTS(SELECT FROM agent_decision_records h WHERE h.organization=tenant
            AND h.decision_id=pending.id AND h.effective_version=escalation.next_version) THEN
        RAISE EXCEPTION 'Resolve the scheduled role, fresh version and timeline'
          USING ERRCODE='invalid_parameter_value';
      END IF;
      UPDATE agent_decisions SET version=escalation.next_version,
          answered_by_role=escalation.reviewer_role,assigned_to=escalation.assignee
        WHERE organization=tenant AND id=decision_key RETURNING * INTO STRICT pending;
      INSERT INTO agent_timers(organization,id,run_id,decision_id,decision_version,action,detail_ref,fire_at)
        SELECT tenant,t.id,pending.run_id,pending.id,pending.version,t.action,t.detail_ref,t.fire_at
          FROM unnest(escalation.schedule) t;
      event_action := 'escalated';
    WHEN 'deny','answer_default' THEN
      IF due.action='answer_default' AND (pending.kind<>'question' OR due.detail_ref IS NULL) THEN
        RAISE EXCEPTION 'Only a question can receive a scheduled answer'
          USING ERRCODE='invalid_parameter_value';
      END IF;
      resolution := CASE due.action WHEN 'deny' THEN 'timed_out' ELSE 'defaulted' END;
      UPDATE agent_decisions SET status='closed',outcome=resolution,
          closed_at=observed,closed_by=actor_name,
          reason_ref=CASE WHEN due.action='deny' THEN due.detail_ref END,
          answer_ref=CASE WHEN due.action='answer_default' THEN due.detail_ref END
        WHERE organization=tenant AND id=decision_key RETURNING * INTO STRICT pending;
      event_action := 'closed';
    ELSE
      RAISE EXCEPTION 'Unknown decision timer action' USING ERRCODE='invalid_parameter_value';
  END CASE;
  UPDATE agent_timers SET fired_at=observed,outcome=coalesce(resolution,event_action)
    WHERE organization=tenant AND id=timer_key;
  SELECT coalesce(max(position),0)+1 INTO next_position FROM agent_decision_records
    WHERE organization=tenant AND decision_id=decision_key;
  INSERT INTO agent_decision_records(organization,id,decision_id,action,actor,review_policy_ref,
      review_policy_version,detail_ref,effective_version,position,at,requested_outcome,
      timer_id,timer_version,escalated_role,escalated_assignee)
    VALUES(tenant,event_key,decision_key,event_action,actor_name,pending.review_policy_ref,
      pending.review_policy_version,due.detail_ref,pending.version,next_position,observed,resolution,
      timer_key,due.decision_version,escalation.reviewer_role,escalation.assignee)
    RETURNING * INTO fact;
  INSERT INTO agent_audit(organization,id,run_id,actor,agent_refs,event,target,outcome,detail_ref,at)
    VALUES(tenant,event_key,pending.run_id,actor_name,ARRAY[]::uuid[],'decision.'||event_action,
      decision_key::text,coalesce(resolution,event_action),due.detail_ref,observed);

  SELECT f.id INTO STRICT original_feed FROM agent_feed_entries e
    JOIN agent_feeds f ON (f.organization,f.id,f.root_run_id)=(e.organization,e.feed_id,e.root_run_id)
    WHERE (e.organization,e.event_id,e.run_id,e.root_run_id)=(tenant,opening.id,pending.run_id,pending.root_run_id)
    FOR UPDATE OF f;
  SELECT coalesce(max(position),0)+1 INTO next_position FROM agent_feed_entries
    WHERE organization=tenant AND feed_id=original_feed;
  INSERT INTO agent_feed_entries(organization,feed_id,position,event_id,root_run_id,
      run_id,session_id,step_sequence,event,visibility,provenance_ref,at)
    VALUES(tenant,original_feed,next_position,event_key,pending.root_run_id,pending.run_id,
      opening.opened_session_id,opening.opened_step,'decision.'||event_action,'public',decision_key,observed);
  IF event_action='closed' THEN
    PERFORM agent_enqueue_wakeup(tenant,
      ROW(event_key,pending.run_id,'decision.closed')::agent_work_target,pending.root_run_id,observed);
  END IF;
  RETURN fact;
END
$body$;

UPDATE agent_schema_version SET version = 22;

--- migration:down
DROP FUNCTION agent_fire_decision_timer(text,uuid,timestamptz,uuid,agent_timer_escalation);
ALTER TABLE agent_decision_records DROP COLUMN timer_id, DROP COLUMN timer_version,
  DROP COLUMN escalated_role, DROP COLUMN escalated_assignee;
ALTER TABLE agent_timers DROP CONSTRAINT agent_timer_binding;
DROP TYPE agent_timer_escalation;
DROP FUNCTION agent_pending_decision_timers(text);
UPDATE agent_schema_version SET version = 21;

--- migration:end
