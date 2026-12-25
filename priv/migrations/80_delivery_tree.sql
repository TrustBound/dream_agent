--- migration:up
-- The publisher may already be finished when its message is dispatched.
-- Fence the shared tree rather than requiring a live publisher process.
CREATE FUNCTION agent_require_delivery_owner(source agent_runs, worker uuid, claim bigint)
RETURNS void LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  tree agent_run_trees;
BEGIN
  SELECT * INTO tree FROM agent_run_trees t
    WHERE (t.organization,t.root_run_id,t.owner,t.generation)=
      (source.organization,source.root_run_id,worker,claim) FOR UPDATE;
  IF NOT FOUND OR tree.lease_until IS NULL OR tree.lease_until<=clock_timestamp() THEN
    RAISE EXCEPTION 'Current publishing tree ownership required' USING ERRCODE='55000';
  END IF;
END
$body$;

CREATE FUNCTION agent_start_delivery(request agent_delivery_start, claim bigint)
RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  target agent_deliveries;
  parent agent_runs;
  tree_key uuid;
  source_key uuid;
  wake agent_wakeups;
  accepted agent_session_inputs;
  ordering text;
BEGIN
  IF request.checked_in IS DISTINCT FROM pg_current_xact_id() OR request.allowed IS NOT TRUE
    OR request.worker IS NULL THEN
    RAISE EXCEPTION 'Missing current delivery authority' USING ERRCODE='42501';
  END IF;
  PERFORM agent_require_admission(request.worker);
  SELECT m.caused_by_run INTO source_key FROM agent_topic_messages m
    WHERE m.organization=request.organization AND m.id=request.message_id AND m.status='accepted';
  IF NOT FOUND OR (source_key IS NULL) IS DISTINCT FROM (claim IS NULL) THEN
    RAISE EXCEPTION 'Delivery origin and claim disagree' USING ERRCODE='55000';
  END IF;
  IF source_key IS NOT NULL THEN
    SELECT r.* INTO STRICT parent FROM agent_runs r
      WHERE r.organization=request.organization AND r.id=source_key;
    PERFORM agent_require_delivery_owner(parent,request.worker,claim);
    SELECT r.* INTO STRICT parent FROM agent_runs r
      WHERE r.organization=request.organization AND r.id=source_key FOR SHARE;
  END IF;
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
  IF parent.id IS NULL THEN
    INSERT INTO agent_run_trees(organization,root_run_id,generation)
      VALUES(target.organization,request.proposed_run,0);
    INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
      run_version,root_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
      limits,mode,driver,caused_by_message)
      VALUES(target.organization,request.proposed_run,target.session_id,target.agent_ref,
        request.agent_name,request.definition_version,request.run_version,request.proposed_run,
        0,request.agent_name,ARRAY[target.agent_ref],'ready',request.started_by,
        request.started_by_roles,request.limits,request.mode,'automatic',target.message_id);
    tree_key := request.proposed_run;
  ELSE
    tree_key := parent.root_run_id;
    BEGIN
      PERFORM agent_check_tree_capacity(target.organization,tree_key,parent.depth+1,NULL);
    EXCEPTION WHEN check_violation THEN
      IF SQLERRM='AgentLimit' THEN RETURN NULL; END IF;
      IF SQLERRM<>'DepthLimit' THEN RAISE; END IF;
      UPDATE agent_deliveries SET status='refused'
        WHERE organization=target.organization AND id=target.id;
      PERFORM agent_record_processing(target.organization,target.session_id,accepted.accepted_position,'depth_limit');
      UPDATE agent_wakeups SET disposition='depth_limit',root_run_id=tree_key
        WHERE organization=target.organization AND trigger_id=target.message_id AND target_id=target.id;
      PERFORM agent_require_delivery_owner(parent,request.worker,claim);
      RETURN NULL;
    END;
    INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
      run_version,root_run_id,parent_run_id,depth,agent_path,agent_refs,status,started_by,started_by_roles,
      limits,mode,driver,caused_by_message)
      VALUES(target.organization,request.proposed_run,target.session_id,target.agent_ref,
        request.agent_name,request.definition_version,request.run_version,tree_key,parent.id,parent.depth+1,
        parent.agent_path || '/' || request.agent_name,array_append(parent.agent_refs,target.agent_ref),
        'ready',parent.started_by,parent.started_by_roles,parent.limits,request.mode,'automatic',target.message_id);
  END IF;
  UPDATE agent_deliveries SET status='started',run_id=request.proposed_run
    WHERE organization=target.organization AND id=target.id;
  PERFORM agent_record_processing(target.organization,target.session_id,accepted.accepted_position,'started');
  UPDATE agent_wakeups SET disposition='bound',root_run_id=tree_key
    WHERE organization=target.organization AND trigger_id=target.message_id AND target_id=target.id;
  PERFORM agent_enqueue_wakeup(target.organization,
    ROW(target.id,request.proposed_run,'delivery_run')::agent_work_target,tree_key,clock_timestamp());
  IF parent.id IS NOT NULL THEN
    PERFORM agent_require_delivery_owner(parent,request.worker,claim);
  END IF;
  RETURN request.proposed_run;
END
$body$;

-- External publications have no tree generation. A run-originated message
-- must use the fenced overload, even for an existing delivery.
CREATE OR REPLACE FUNCTION agent_start_delivery(request agent_delivery_start)
RETURNS uuid LANGUAGE sql SECURITY INVOKER AS $body$
  SELECT agent_start_delivery(request,NULL::bigint)
$body$;
UPDATE agent_schema_version SET version=80;
--- migration:down
CREATE OR REPLACE FUNCTION agent_start_delivery(request agent_delivery_start)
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
DROP FUNCTION agent_start_delivery(agent_delivery_start,bigint);
DROP FUNCTION agent_require_delivery_owner(agent_runs,uuid,bigint);
UPDATE agent_schema_version SET version=79;
--- migration:end
