--- migration:up
-- The adapter resolves name or ID against authorized background registrations.
-- It locks current authority and the eligible input in session order. These
-- composites are private transaction facts and must never come from a client.
CREATE TYPE agent_scoped_message AS (
  action_ref uuid, revision uuid, address_id uuid, payload_ref uuid
);
CREATE TYPE agent_message_grant AS (
  checked_in xid8, permitted boolean, authority_ref uuid,
  organization text, parent_id uuid, target_session uuid, agent_ref uuid,
  definition_version text, approved agent_scoped_message
);
CREATE TYPE agent_message_continuation AS (
  id uuid, run_version uuid, report_trigger uuid
);

-- Keep original address, routing evidence and both journals. A new message
-- to a completed instance replaces that run for this session, never its steps.
CREATE TABLE agent_helper_messages (
  organization text NOT NULL,
  action_ref uuid NOT NULL,
  revision uuid NOT NULL,
  authority_ref uuid NOT NULL,
  parent_id uuid NOT NULL,
  parent_session uuid NOT NULL,
  parent_sequence bigint NOT NULL,
  address_id uuid NOT NULL,
  agent_ref uuid NOT NULL,
  definition_version text NOT NULL,
  replaced_id uuid,
  child_id uuid NOT NULL,
  child_session uuid NOT NULL,
  child_sequence bigint NOT NULL,
  PRIMARY KEY (organization,action_ref),
  UNIQUE (organization,replaced_id),
  UNIQUE (organization,parent_session,parent_sequence),
  UNIQUE (organization,child_session,child_sequence),
  FOREIGN KEY (organization,address_id,child_session)
    REFERENCES agent_runs(organization,id,session_id),
  FOREIGN KEY (organization,replaced_id,child_session)
    REFERENCES agent_runs(organization,id,session_id),
  FOREIGN KEY (organization,child_id,parent_id)
    REFERENCES agent_runs(organization,id,parent_run_id),
  FOREIGN KEY (organization,parent_session,parent_sequence,parent_id)
    REFERENCES agent_steps(organization,session_id,sequence,run_id),
  FOREIGN KEY (organization,child_session,child_sequence,child_id)
    REFERENCES agent_steps(organization,session_id,sequence,run_id)
);
ALTER TABLE agent_helper_messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_helper_messages FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_helper_messages
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );
CREATE TRIGGER agent_preserve_helper_messages
BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_helper_messages
FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- Called in the trusted transaction after current authorization for the
-- resolved background child. Complete starts in a later transaction.
CREATE FUNCTION agent_save_helper_message(
  tenant text, sender uuid, worker uuid, claim bigint, expected_version uuid,
  message agent_scoped_message, basis agent_message_grant,
  expected_child uuid, child_version uuid, continuation agent_message_continuation
) RETURNS agent_helper_messages LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  parent agent_runs;
  previous agent_runs;
  target agent_runs;
  origin agent_steps;
  delivered agent_steps;
  receipt agent_helper_messages;
  replaced uuid;
BEGIN
  parent := agent_lock_worker(tenant,sender,worker,claim);
  IF basis.checked_in IS DISTINCT FROM pg_current_xact_id() OR basis.permitted IS NOT TRUE
     OR basis.authority_ref IS NULL OR basis.approved IS DISTINCT FROM message
     OR (basis.organization,basis.parent_id) IS DISTINCT FROM (tenant,sender)
     OR message IS NOT DISTINCT FROM NULL OR message.payload_ref IS NULL THEN
    RAISE EXCEPTION 'Missing current message authority' USING ERRCODE='insufficient_privilege';
  END IF;
  SELECT m.* INTO receipt FROM agent_helper_messages m
    WHERE (m.organization,m.action_ref)=(tenant,message.action_ref);
  IF FOUND THEN
    PERFORM 1 FROM agent_steps s WHERE
      (s.organization,s.session_id,s.sequence,s.run_id,s.payload_ref)=
      (tenant,receipt.parent_session,receipt.parent_sequence,sender,message.payload_ref);
    IF NOT FOUND OR (receipt.parent_id,receipt.revision,receipt.address_id,receipt.agent_ref,
        receipt.definition_version,receipt.child_session) IS DISTINCT FROM
        (sender,message.revision,message.address_id,basis.agent_ref,basis.definition_version,
         basis.target_session) THEN
      RAISE EXCEPTION 'Message changed' USING ERRCODE='object_not_in_prerequisite_state';
    END IF;
    RETURN receipt;
  END IF;
  IF parent.status <> 'running' OR parent.run_version IS DISTINCT FROM expected_version THEN
    RAISE EXCEPTION 'Sender changed' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  -- Serialize admission on the tree before checking the last run for the
  -- addressed session. Also invalidate an older repeatable-read snapshot.
  UPDATE agent_run_trees SET generation=generation
    WHERE organization=tenant AND root_run_id=parent.root_run_id;
  PERFORM 1 FROM agent_sessions s WHERE (s.organization,s.id)=(tenant,basis.target_session)
    FOR UPDATE;
  WITH RECURSIVE lineage(id) AS (
    SELECT message.address_id
    UNION
    SELECT m.child_id FROM agent_helper_messages m JOIN lineage l ON l.id=m.replaced_id
      WHERE (m.organization,m.parent_id,m.child_session)=(tenant,sender,basis.target_session)
  )
  SELECT r.* INTO previous
    FROM agent_runs a JOIN agent_background_helpers b
      ON (b.organization,b.child_id,b.parent_id)=(a.organization,a.id,a.parent_run_id)
    JOIN agent_runs r ON (r.organization,r.parent_run_id,r.root_run_id,r.session_id)=
                         (a.organization,a.parent_run_id,a.root_run_id,a.session_id)
    JOIN agent_background_helpers current_child
      ON (current_child.organization,current_child.child_id,current_child.parent_id)=
         (r.organization,r.id,r.parent_run_id)
    WHERE (a.organization,a.id,a.parent_run_id,a.root_run_id,a.session_id)=
          (tenant,message.address_id,sender,parent.root_run_id,basis.target_session)
      AND a.agent_ref=basis.agent_ref AND r.id IN (SELECT id FROM lineage)
      AND (r.id,r.run_version,r.agent_ref,r.definition_version)=
          (expected_child,child_version,basis.agent_ref,basis.definition_version)
      AND NOT EXISTS(SELECT FROM agent_helper_messages m
        WHERE m.organization=tenant AND m.replaced_id=r.id)
    FOR UPDATE OF r;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Background destination unavailable' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  IF previous.status='finished' THEN
    replaced := previous.id;
    PERFORM agent_check_tree_capacity(tenant,parent.root_run_id,previous.depth,NULL);
    INSERT INTO agent_runs(organization,id,session_id,agent_ref,agent_name,definition_version,
        run_version,root_run_id,parent_run_id,depth,agent_path,agent_refs,status,
        started_by,started_by_roles,limits,mode,driver,crash_threshold)
      VALUES(tenant,continuation.id,previous.session_id,previous.agent_ref,previous.agent_name,
        previous.definition_version,continuation.run_version,parent.root_run_id,parent.id,
        previous.depth,previous.agent_path,previous.agent_refs,'ready',previous.started_by,
        previous.started_by_roles,previous.limits,previous.mode,previous.driver,previous.crash_threshold)
      RETURNING * INTO STRICT target;
    INSERT INTO agent_background_helpers(organization,child_id,parent_id,trigger_id)
      VALUES(tenant,target.id,parent.id,continuation.report_trigger);
  ELSE
    target := previous;
  END IF;
  origin := agent_start_step(tenant,sender,worker,claim,
    CASE WHEN replaced IS NULL THEN 'notice' ELSE 'agent_spawned' END,
    NULL,NULL,message.payload_ref,'{}');
  IF replaced IS NOT NULL THEN
    INSERT INTO agent_helper_steps(organization,child_id,parent_id,parent_session,parent_sequence,kind)
      VALUES(tenant,target.id,parent.id,origin.session_id,origin.sequence,origin.kind);
  END IF;
  delivered := agent_start_step(tenant,target.id,worker,claim,'user_message',
    NULL,NULL,message.payload_ref,'{}');
  INSERT INTO agent_helper_messages(organization,action_ref,revision,authority_ref,
      parent_id,parent_session,parent_sequence,address_id,agent_ref,definition_version,
      replaced_id,child_id,child_session,child_sequence)
    VALUES(tenant,message.action_ref,message.revision,basis.authority_ref,
      sender,origin.session_id,origin.sequence,message.address_id,target.agent_ref,target.definition_version,
      replaced,target.id,delivered.session_id,delivered.sequence)
    RETURNING * INTO STRICT receipt;
  RETURN receipt;
END
$body$;

-- A start alone never wakes a worker. Commit the queue entry with the
-- matching child input and leave ordering and admission to the driver.
CREATE FUNCTION agent_queue_helper_message() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  work agent_work_target;
  tree uuid;
BEGIN
  SELECT m.action_ref,m.child_id,'agent.message',r.root_run_id
    INTO work.trigger_id,work.target_id,work.cause,tree
    FROM agent_helper_messages m JOIN agent_runs r
      ON (r.organization,r.id,r.session_id)=(m.organization,m.child_id,m.child_session)
    WHERE (m.organization,m.child_session,m.child_sequence,m.child_id)=
          (NEW.organization,NEW.session_id,NEW.sequence,NEW.run_id);
  IF FOUND THEN
    PERFORM agent_enqueue_wakeup(NEW.organization,work,tree,NEW.finished_at);
  END IF;
  RETURN NULL;
END
$body$;
CREATE TRIGGER agent_helper_message_ready
AFTER UPDATE OF state ON agent_steps
FOR EACH ROW WHEN (NEW.kind='user_message' AND OLD.state='started' AND NEW.state='finished')
EXECUTE FUNCTION agent_queue_helper_message();

UPDATE agent_schema_version SET version = 32;

--- migration:down
DROP TRIGGER agent_helper_message_ready ON agent_steps;
DROP FUNCTION agent_queue_helper_message();
DROP FUNCTION agent_save_helper_message(text,uuid,uuid,bigint,uuid,agent_scoped_message,
  agent_message_grant,uuid,uuid,agent_message_continuation);
DROP TABLE agent_helper_messages;
DROP TYPE agent_message_continuation;
DROP TYPE agent_message_grant;
DROP TYPE agent_scoped_message;
UPDATE agent_schema_version SET version = 31;

--- migration:end
