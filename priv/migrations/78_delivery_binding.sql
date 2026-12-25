--- migration:up
-- The trusted dispatcher resolves the subject, protects current authority
-- and checks registration in this transaction. A subscriber starts its own
-- tree. Its publication cause does not delegate the publisher's lease.
CREATE TYPE agent_delivery_start AS (
  checked_in xid8, allowed boolean, worker uuid, organization text,
  message_id uuid, delivery_id uuid, subscriber uuid, session_id uuid,
  proposed_run uuid, run_version uuid, definition_version text, agent_name text,
  started_by text, started_by_roles text[], limits jsonb, mode text
);

CREATE FUNCTION agent_start_delivery(request agent_delivery_start)
RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  target agent_deliveries;
  wake agent_wakeups;
  accepted agent_session_inputs;
  ordering text;
BEGIN
  IF request.checked_in IS DISTINCT FROM pg_current_xact_id() OR request.allowed IS NOT TRUE
    OR request.worker IS NULL THEN
    RAISE EXCEPTION 'Missing current delivery authority' USING ERRCODE='42501';
  END IF;
  PERFORM agent_require_admission(request.worker);
  SELECT * INTO target FROM agent_deliveries d
    WHERE (d.organization,d.id,d.message_id,d.agent_ref)=
      (request.organization,request.delivery_id,request.message_id,request.subscriber)
    FOR UPDATE;
  IF NOT FOUND OR target.session_id IS DISTINCT FROM request.session_id
    OR target.session_id IS NULL OR target.status='refused' THEN
    RAISE EXCEPTION 'Unresolved or changed delivery' USING ERRCODE='55000';
  END IF;
  IF target.status='started' THEN RETURN target.run_id; END IF;
  SELECT s.input_order INTO ordering FROM agent_sessions s
    WHERE s.organization=target.organization AND s.id=target.session_id FOR UPDATE;
  SELECT * INTO wake FROM agent_wakeups w
    WHERE (w.organization,w.trigger_id,w.target_id)=(target.organization,target.message_id,target.id)
      AND w.cause='topic_delivery' AND w.root_run_id IS NULL AND w.disposition='ready'
      AND w.accepted_transaction IS DISTINCT FROM pg_current_xact_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'No committed delivery wake' USING ERRCODE='55000'; END IF;
  SELECT i.* INTO accepted FROM agent_session_inputs i JOIN agent_delivery_sources s
    ON (i.organization,i.source_item,i.source_ref)=(s.organization,s.delivery_id,s.source_ref)
    WHERE i.organization=target.organization AND i.session_id=target.session_id
      AND s.delivery_id=target.id;
  IF NOT FOUND OR EXISTS (SELECT FROM agent_input_processing p
    WHERE (p.organization,p.session_id,p.accepted_position)=
      (target.organization,target.session_id,accepted.accepted_position)) THEN
    RAISE EXCEPTION 'No unprocessed delivery input' USING ERRCODE='55000';
  END IF;
  IF EXISTS (SELECT FROM agent_runs r WHERE r.organization=target.organization
      AND r.session_id=target.session_id AND r.status<>'finished')
    OR EXISTS (SELECT FROM agent_session_inputs i WHERE i.organization=target.organization
      AND i.session_id=target.session_id AND i.accepted_position<accepted.accepted_position
      AND (ordering='shared' OR i.source_ref=accepted.source_ref)
      AND NOT EXISTS (SELECT FROM agent_input_processing p WHERE
        (p.organization,p.session_id,p.accepted_position)=(i.organization,i.session_id,i.accepted_position))) THEN
    RETURN NULL;
  END IF;
  INSERT INTO agent_run_trees(organization,root_run_id,generation)
    VALUES(target.organization,request.proposed_run,0);
  INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
    run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
    limits,mode,driver,caused_by_message)
    VALUES(target.organization,request.proposed_run,target.session_id,target.agent_ref,
      request.agent_name,request.definition_version,request.run_version,request.proposed_run,
      0,request.agent_name,ARRAY[target.agent_ref],'ready',request.started_by,
      request.started_by_roles,request.limits,request.mode,'automatic',target.message_id);
  UPDATE agent_deliveries SET status='started',run_id=request.proposed_run
    WHERE organization=target.organization AND id=target.id;
  PERFORM agent_record_processing(target.organization,target.session_id,accepted.accepted_position,'started');
  UPDATE agent_wakeups SET disposition='bound',root_run_id=request.proposed_run
    WHERE organization=target.organization AND trigger_id=target.message_id AND target_id=target.id;
  PERFORM agent_enqueue_wakeup(target.organization,
    ROW(target.id,request.proposed_run,'delivery_run')::agent_work_target,request.proposed_run,clock_timestamp());
  RETURN request.proposed_run;
END
$body$;
UPDATE agent_schema_version SET version=78;
--- migration:down
DROP FUNCTION agent_start_delivery(agent_delivery_start);
DROP TYPE agent_delivery_start;
UPDATE agent_schema_version SET version=77;
--- migration:end
