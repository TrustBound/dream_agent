--- migration:up
-- The trusted adapter has checked the pinned plan and decoded each failed
-- result under current authority. Never take failure IDs or control evidence
-- from a client. All participants use the same tree lock as child admission.
CREATE TYPE agent_sibling_stop AS (
  request agent_control_request, basis agent_control_authority,
  next_version uuid, event_key uuid
);

CREATE FUNCTION agent_stop_required_group(
  tenant text, parent_key uuid, worker uuid, claim bigint, expected_version uuid,
  group_key text, failed uuid[], siblings agent_sibling_stop[], result_body uuid,
  facts agent_audit_fact[], events agent_feed_fact[], targets agent_work_target[]
) RETURNS agent_steps LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  parent agent_runs;
  batch agent_steps;
  stop agent_sibling_stop;
  incomplete boolean;
  active uuid[];
  recorded uuid[];
  requested uuid[];
BEGIN
  parent := agent_lock_worker(tenant,parent_key,worker,claim);
  SELECT * INTO batch FROM agent_steps
    WHERE organization=tenant AND run_id=parent.id AND session_id=parent.session_id
      AND definition_version=parent.definition_version AND workflow_key=group_key
      AND kind='workflow_step' AND state='started' AND payload_ref IS NOT NULL
      AND start_transaction IS DISTINCT FROM pg_current_xact_id() FOR UPDATE;
  IF NOT FOUND OR parent.run_version IS DISTINCT FROM expected_version
     OR result_body IS NULL OR siblings IS NULL OR coalesce(cardinality(failed),0)=0 THEN
    RAISE EXCEPTION 'Required group unavailable' USING ERRCODE='55000';
  END IF;

  SELECT bool_or((c.status='finished') IS DISTINCT FROM (s.state='finished')),
         array_agg(c.id ORDER BY c.id) FILTER (WHERE c.status<>'finished' AND s.state='started'),
         array_agg(c.id ORDER BY c.id) FILTER (WHERE c.status='finished' AND s.state='finished'
           AND s.result_ref IS NOT NULL AND c.id=ANY(failed))
    INTO incomplete,active,recorded
    FROM agent_workflow_children w
    JOIN agent_steps s ON (s.organization,s.session_id,s.sequence)=(w.organization,w.parent_session,w.slot_sequence)
    JOIN agent_runs c ON (c.organization,c.id)=(w.organization,w.child_id)
    WHERE w.organization=tenant AND w.parent_session=parent.session_id AND w.parent_id=parent.id
      AND w.group_sequence=batch.sequence AND c.root_run_id=parent.root_run_id;
  SELECT array_agg((x.request).member ORDER BY (x.request).member) INTO requested
    FROM unnest(siblings) x;
  IF incomplete OR recorded IS DISTINCT FROM ARRAY(SELECT id FROM unnest(failed) id ORDER BY id)
     OR active IS DISTINCT FROM requested THEN
    RAISE EXCEPTION 'Required group changed' USING ERRCODE='55000';
  END IF;

  FOREACH stop IN ARRAY siblings LOOP
    IF (stop.request).operation IS DISTINCT FROM 'cancel'
       OR (stop.request).organization IS DISTINCT FROM tenant THEN
      RAISE EXCEPTION 'Invalid sibling cancellation' USING ERRCODE='55000';
    END IF;
    PERFORM agent_control_run(stop.request,stop.basis,worker,claim,stop.next_version,stop.event_key);
  END LOOP;

  -- Closing the original step also blocks agent_start_workflow_child.
  batch := agent_finish_step(tenant,parent.id,worker,claim,batch.sequence,result_body,
    '{}',facts,events,targets);
  PERFORM agent_lock_worker(tenant,parent.id,worker,claim);
  RETURN batch;
END
$body$;

UPDATE agent_schema_version SET version = 62;

--- migration:down
DROP FUNCTION agent_stop_required_group(text,uuid,uuid,bigint,uuid,text,uuid[],
  agent_sibling_stop[],uuid,agent_audit_fact[],agent_feed_fact[],agent_work_target[]);
DROP TYPE agent_sibling_stop;
UPDATE agent_schema_version SET version = 61;

--- migration:end
