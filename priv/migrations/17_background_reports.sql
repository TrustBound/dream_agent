--- migration:up
-- A background helper has a durable work identity before it can report.
-- The harness supplies it once, together with the initial child IDs.
CREATE TABLE agent_background_helpers (
  organization text NOT NULL,
  child_id uuid NOT NULL,
  parent_id uuid NOT NULL,
  trigger_id uuid NOT NULL,
  PRIMARY KEY (organization,child_id),
  UNIQUE (organization,trigger_id,parent_id),
  FOREIGN KEY (organization,child_id,parent_id)
    REFERENCES agent_runs(organization,id,parent_run_id)
);
CREATE INDEX agent_background_parent ON agent_background_helpers(organization,parent_id);
ALTER TABLE agent_background_helpers ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_background_helpers FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_background_helpers
  USING (
    organization = NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user = 'agent_runtime' AND current_setting('dream_agent.scope',true) = 'runtime')
  );
CREATE TRIGGER agent_keep_background_helpers
BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_background_helpers
FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

CREATE FUNCTION agent_start_background_helper(
  tenant text, parent_key uuid, worker uuid, claim bigint,
  expected_version uuid, child agent_helper_start, trigger_key uuid
) RETURNS agent_steps LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  started agent_steps;
BEGIN
  started := agent_start_helper(tenant,parent_key,worker,claim,expected_version,child);
  INSERT INTO agent_background_helpers(organization,child_id,parent_id,trigger_id)
    VALUES(tenant,child.id,parent_key,trigger_key);
  RETURN started;
END
$body$;

-- Finish through agent_finish_step or the journal batch writer. A rollback
-- removes the queue entry, report completion and notification together.
CREATE FUNCTION agent_queue_helper_report() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  work agent_work_target;
  tree uuid;
BEGIN
  SELECT b.trigger_id,b.parent_id,'report' INTO work
    FROM agent_helper_steps h JOIN agent_background_helpers b
      ON (b.organization,b.child_id,b.parent_id)=(h.organization,h.child_id,h.parent_id)
    WHERE (h.organization,h.parent_session,h.parent_sequence,h.parent_id,h.kind)=
      (NEW.organization,NEW.session_id,NEW.sequence,NEW.run_id,NEW.kind);
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  -- Also invalidate any older admission or parking snapshot.
  UPDATE agent_run_trees t SET generation=t.generation FROM agent_runs r
    WHERE (r.organization,r.id)=(NEW.organization,NEW.run_id)
      AND (t.organization,t.root_run_id)=(r.organization,r.root_run_id)
    RETURNING t.root_run_id INTO STRICT tree;
  PERFORM agent_enqueue_wakeup(NEW.organization,work,tree,NEW.finished_at);
  RETURN NULL;
END
$body$;
CREATE TRIGGER agent_report_ready
AFTER UPDATE OF state ON agent_steps
FOR EACH ROW WHEN (NEW.kind='agent_report' AND OLD.state='started' AND NEW.state='finished')
EXECUTE FUNCTION agent_queue_helper_report();

-- Recover the children a parked parent is waiting for in spawn order.
-- A committed but unconsumed report still belongs to the waiting snapshot.
CREATE FUNCTION agent_pending_helpers(tenant text, parent_key uuid)
RETURNS SETOF uuid LANGUAGE sql STABLE SECURITY INVOKER AS $body$
  SELECT b.child_id FROM agent_background_helpers b
    JOIN agent_helper_steps h ON (h.organization,h.parent_id,h.child_id,h.kind)=
      (b.organization,b.parent_id,b.child_id,'agent_spawned')
    LEFT JOIN agent_wakeups w ON (w.organization,w.trigger_id,w.target_id,w.cause)=
      (b.organization,b.trigger_id,b.parent_id,'report')
    WHERE b.organization=tenant AND b.parent_id=parent_key
      AND (w.trigger_id IS NULL OR w.disposition IN ('ready','claimed'))
    ORDER BY h.parent_sequence
$body$;

-- Serialize the final check with publishing the report. The caller has
-- checked its other work and current permission in the same transaction.
CREATE FUNCTION agent_park_for_helpers(
  tenant text, parent_key uuid, worker uuid, claim bigint,
  expected_version uuid, next_version uuid
) RETURNS agent_runs LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  parent agent_runs;
  pending boolean;
  available boolean;
BEGIN
  parent := agent_lock_worker(tenant,parent_key,worker,claim);
  IF parent.run_version IS DISTINCT FROM expected_version OR parent.status <> 'running' THEN
    RAISE EXCEPTION 'Parent changed' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  SELECT bool_or(w.trigger_id IS NULL), bool_or(w.disposition IN ('ready','claimed'))
    INTO pending, available
    FROM agent_background_helpers b LEFT JOIN agent_wakeups w
      ON (w.organization,w.trigger_id,w.target_id,w.root_run_id,w.cause)=
         (b.organization,b.trigger_id,b.parent_id,parent.root_run_id,'report')
    WHERE b.organization=tenant AND b.parent_id=parent_key;
  IF pending IS NOT TRUE OR available IS TRUE THEN
    RETURN parent;
  END IF;
  PERFORM agent_lock_worker(tenant,parent_key,worker,claim);
  UPDATE agent_runs SET status='waiting',run_version=next_version
    WHERE organization=tenant AND id=parent_key RETURNING * INTO STRICT parent;
  RETURN parent;
END
$body$;

-- Consume an eligible report selected by the session driver. Return the
-- original report step for the parent transition, never a second copy.
-- A null result means there was no eligible unconsumed row to take.
CREATE FUNCTION agent_take_helper_report(
  tenant text, parent_key uuid, worker uuid, claim bigint,
  expected_version uuid, next_version uuid, trigger_key uuid
) RETURNS agent_steps LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  parent agent_runs;
  report agent_steps;
BEGIN
  parent := agent_lock_worker(tenant,parent_key,worker,claim);
  SELECT s.* INTO report FROM agent_wakeups w
    JOIN agent_background_helpers b ON (b.organization,b.trigger_id,b.parent_id)=
      (w.organization,w.trigger_id,w.target_id)
    JOIN agent_helper_steps h ON (h.organization,h.child_id,h.parent_id)=
      (b.organization,b.child_id,b.parent_id)
    JOIN agent_steps s ON (s.organization,s.session_id,s.sequence,s.run_id)=
      (h.organization,h.parent_session,h.parent_sequence,h.parent_id)
    WHERE (w.organization,w.trigger_id,w.target_id,w.root_run_id,w.cause)=
      (tenant,trigger_key,parent_key,parent.root_run_id,'report')
      AND h.kind='agent_report' AND s.kind='agent_report' AND s.state='finished'
      AND w.disposition IN ('ready','claimed')
    FOR UPDATE OF w SKIP LOCKED;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  IF parent.run_version IS DISTINCT FROM expected_version OR expected_version=next_version THEN
    RAISE EXCEPTION 'Parent changed or new version missing' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  IF parent.status='waiting' AND parent.driver='automatic' THEN
    PERFORM agent_resume_member(tenant,parent_key,worker,claim,expected_version,next_version);
  ELSE
    PERFORM agent_lock_worker(tenant,parent_key,worker,claim);
    UPDATE agent_runs SET status=CASE status WHEN 'waiting' THEN 'ready' ELSE status END,
      run_version=next_version WHERE organization=tenant AND id=parent_key;
  END IF;
  UPDATE agent_wakeups SET disposition='consumed',claimed_generation=claim
    WHERE (organization,trigger_id,target_id)=(tenant,trigger_key,parent_key);
  RETURN report;
END
$body$;

UPDATE agent_schema_version SET version = 17;

--- migration:down
DROP FUNCTION agent_take_helper_report(text,uuid,uuid,bigint,uuid,uuid,uuid);
DROP FUNCTION agent_park_for_helpers(text,uuid,uuid,bigint,uuid,uuid);
DROP FUNCTION agent_pending_helpers(text,uuid);
DROP TRIGGER agent_report_ready ON agent_steps;
DROP FUNCTION agent_queue_helper_report();
DROP FUNCTION agent_start_background_helper(text,uuid,uuid,bigint,uuid,agent_helper_start,uuid);
DROP TABLE agent_background_helpers;
UPDATE agent_schema_version SET version = 16;

--- migration:end
