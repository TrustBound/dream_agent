--- migration:up
-- Only trusted adapters construct this evidence, after authenticating the
-- principal and locking the applicable permissions and transcript sources.
CREATE TYPE agent_control_request AS (
  organization text, member uuid, expected_version uuid, operation text, detail_ref uuid
);
CREATE TYPE agent_control_authority AS (
  checked_in xid8, caller agent_respondent, approved agent_control_request,
  verdict text, authority_ref uuid
);

CREATE TABLE agent_run_controls (
  organization text NOT NULL, run_id uuid NOT NULL, event_id uuid PRIMARY KEY REFERENCES agent_audit(id),
  prior_version uuid NOT NULL, next_version uuid NOT NULL, authority_ref uuid NOT NULL,
  session_id uuid NOT NULL, cancellation_step bigint,
  FOREIGN KEY(organization,run_id,session_id) REFERENCES agent_runs(organization,id,session_id),
  FOREIGN KEY(organization,session_id,cancellation_step,run_id) REFERENCES agent_steps(organization,session_id,sequence,run_id)
);
ALTER TABLE agent_run_controls ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_run_controls FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_run_controls
  USING (organization=NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime'));
CREATE TRIGGER agent_preserve_controls BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_run_controls FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
CREATE INDEX agent_control_history ON agent_run_controls(organization,run_id,cancellation_step);

-- An old worker may still have the same lease after an explicit resume.
-- Its late receipt belongs to evidence, never to an ordinary completion.
CREATE FUNCTION agent_check_interrupted_step() RETURNS trigger LANGUAGE plpgsql AS $body$
BEGIN
  IF EXISTS(SELECT FROM agent_run_controls WHERE organization=OLD.organization
      AND run_id=OLD.run_id AND cancellation_step>OLD.sequence) THEN
    RAISE EXCEPTION 'Step was interrupted by cancellation' USING ERRCODE='55000';
  END IF;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_guard_interrupted_step BEFORE UPDATE OF state ON agent_steps
  FOR EACH ROW WHEN (OLD.kind IN ('tool_call','model_call') AND OLD.state='started' AND NEW.state='finished')
  EXECUTE FUNCTION agent_check_interrupted_step();

CREATE FUNCTION agent_control_run(
  request agent_control_request, basis agent_control_authority,
  worker uuid, claim bigint, next_version uuid, event_key uuid
) RETURNS agent_runs LANGUAGE plpgsql VOLATILE SECURITY INVOKER AS $body$
DECLARE
  tenant text := request.organization;
  caller agent_respondent := basis.caller;
  tree agent_run_trees;
  selected agent_runs;
  pending agent_decisions;
  changed timestamptz;
  position_key bigint;
BEGIN
  PERFORM agent_check_scope_role();
  IF tenant IS NULL OR tenant IS DISTINCT FROM NULLIF(current_setting('dream_agent.organization',true),'')
     OR caller.organization IS DISTINCT FROM tenant OR caller.submitter IS NULL
     OR caller.agent_refs IS NULL OR array_position(caller.agent_refs,NULL) IS NOT NULL
     OR request.detail_ref IS NULL OR basis.approved IS DISTINCT FROM request
     OR basis.checked_in IS DISTINCT FROM pg_current_xact_id()
     OR basis.verdict IS DISTINCT FROM 'allow' OR basis.authority_ref IS NULL THEN
    RAISE EXCEPTION 'Missing current control authority' USING ERRCODE='42501';
  END IF;

  SELECT t.* INTO tree FROM agent_run_trees t JOIN agent_runs r
    ON (r.organization,r.root_run_id)=(t.organization,t.root_run_id)
    WHERE r.organization=tenant AND r.id=request.member FOR UPDATE OF t;
  SELECT * INTO selected FROM agent_runs WHERE organization=tenant
    AND id=request.member AND root_run_id=tree.root_run_id FOR UPDATE;
  IF NOT FOUND OR worker IS NULL OR tree.owner IS DISTINCT FROM worker
     OR tree.generation IS DISTINCT FROM claim OR tree.lease_until IS NULL
     OR tree.lease_until<=clock_timestamp()
     OR selected.run_version IS DISTINCT FROM request.expected_version
     OR next_version IS NULL OR next_version=selected.run_version THEN
    RAISE EXCEPTION 'Stale run control' USING ERRCODE='55000';
  END IF;
  IF request.operation='cancel' AND selected.status<>'finished' THEN
    -- Cancel descendants first in this same transaction. Never let a
    -- partial tree cancellation commit through the parent operation.
    IF EXISTS (WITH RECURSIVE children(id) AS (
        SELECT id FROM agent_runs WHERE organization=tenant AND parent_run_id=selected.id
        UNION SELECT r.id FROM agent_runs r JOIN children c ON r.parent_run_id=c.id
          WHERE r.organization=tenant
      ) SELECT FROM children c JOIN agent_runs r ON r.id=c.id
          WHERE r.organization=tenant AND r.status<>'finished') THEN
      RAISE EXCEPTION 'Active descendants remain' USING ERRCODE='55000';
    END IF;
    PERFORM FROM agent_sessions WHERE organization=tenant AND id=selected.session_id FOR UPDATE;
    SELECT coalesce(max(sequence),0)+1 INTO position_key FROM agent_steps
      WHERE organization=tenant AND session_id=selected.session_id;
    changed := clock_timestamp();
    INSERT INTO agent_steps(organization,session_id,sequence,run_id,definition_version,
      kind,state,payload_ref,started_at,finished_at)
      VALUES(tenant,selected.session_id,position_key,selected.id,selected.definition_version,
        'cancel','finished',request.detail_ref,changed,changed);
    FOR pending IN SELECT * FROM agent_decisions WHERE organization=tenant
        AND run_id=selected.id AND status='open' ORDER BY id FOR UPDATE LOOP
      UPDATE agent_decisions SET status='closed',outcome='cancelled',closed_by=caller.submitter,
        closed_at=changed,reason_ref=request.detail_ref WHERE organization=tenant AND id=pending.id;
      INSERT INTO agent_decision_records(id,organization,decision_id,position,action,actor,
        effective_version,review_policy_ref,review_policy_version,authority_ref,detail_ref,
        requested_outcome,at)
        SELECT gen_random_uuid(),tenant,pending.id,coalesce(max(position),0)+1,'closed',caller.submitter,
          pending.version,pending.review_policy_ref,pending.review_policy_version,basis.authority_ref,
          request.detail_ref,'cancelled',changed FROM agent_decision_records
          WHERE organization=tenant AND decision_id=pending.id;
    END LOOP;
    UPDATE agent_runs SET status='finished',finished_at=changed,run_version=next_version,
      outcome=jsonb_build_object('status','cancelled','event',event_key,'reason_ref',request.detail_ref)
      WHERE organization=tenant AND id=request.member RETURNING * INTO STRICT selected;
  ELSIF request.operation='resume' AND selected.status='finished'
      AND selected.outcome->>'status'='cancelled' THEN
    -- The authorized transcript reference is supplied after reconstruction.
    -- Admission to running remains a separate driver operation.
    PERFORM agent_check_tree_capacity(tenant,selected.root_run_id,selected.depth,selected.id);
    changed := clock_timestamp();
    UPDATE agent_runs SET status='ready',finished_at=NULL,outcome=NULL,run_version=next_version
      WHERE organization=tenant AND id=request.member RETURNING * INTO STRICT selected;
  ELSE
    RAISE EXCEPTION 'Invalid run transition' USING ERRCODE='55000';
  END IF;
  INSERT INTO agent_audit(organization,id,run_id,actor,authority_agent_ref,agent_refs,
      event,target,outcome,detail_ref,at)
    VALUES(tenant,event_key,selected.id,caller.submitter,caller.authority_agent_ref,caller.agent_refs,
      'run.'||request.operation,selected.id::text,'applied',request.detail_ref,changed);
  INSERT INTO agent_run_controls VALUES(tenant,selected.id,event_key,request.expected_version,
    next_version,basis.authority_ref,selected.session_id,position_key);
  IF tree.lease_until<=clock_timestamp() THEN
    RAISE EXCEPTION 'Expired control claim' USING ERRCODE='55000';
  END IF;
  RETURN selected;
END
$body$;

-- Save the action binding with its journal start, before dispatch. The
-- adapter supplies the original identity instead of a provider call ID.
CREATE TABLE agent_tool_dispatches (
  organization text NOT NULL, run_id uuid NOT NULL, session_id uuid NOT NULL,
  sequence bigint NOT NULL, action_ref uuid NOT NULL, revision uuid NOT NULL,
  PRIMARY KEY(organization,run_id,session_id,sequence,action_ref,revision),
  FOREIGN KEY(organization,session_id,sequence,run_id) REFERENCES agent_steps(organization,session_id,sequence,run_id),
  FOREIGN KEY(organization,action_ref,revision) REFERENCES agent_action_revisions
);
CREATE FUNCTION agent_guard_dispatch() RETURNS trigger LANGUAGE plpgsql AS $body$
BEGIN
  IF NOT EXISTS(SELECT FROM agent_steps s WHERE
    (s.organization,s.run_id,s.session_id,s.sequence)=(NEW.organization,NEW.run_id,NEW.session_id,NEW.sequence)
    AND s.kind='tool_call' AND s.state='started' AND s.start_transaction=pg_current_xact_id()) THEN
    RAISE EXCEPTION 'Dispatch needs an original tool start' USING ERRCODE='55000';
  END IF;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_bind_dispatch BEFORE INSERT ON agent_tool_dispatches
  FOR EACH ROW EXECUTE FUNCTION agent_guard_dispatch();

CREATE TABLE agent_tool_evidence (
  organization text NOT NULL, run_id uuid NOT NULL, session_id uuid NOT NULL,
  sequence bigint NOT NULL, action_ref uuid NOT NULL, revision uuid NOT NULL,
  receipt_id uuid NOT NULL, body_ref uuid NOT NULL, feed_id uuid NOT NULL,
  PRIMARY KEY(organization,receipt_id),
  FOREIGN KEY(organization,run_id,session_id,sequence,action_ref,revision)
    REFERENCES agent_tool_dispatches
);
ALTER TABLE agent_tool_dispatches ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_tool_dispatches FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_tool_dispatches
  USING (organization=NULLIF(current_setting('dream_agent.organization',true),''));
ALTER TABLE agent_tool_evidence ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_tool_evidence FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_tool_evidence
  USING (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_preserve_dispatch BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_tool_dispatches FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_preserve_tool_evidence BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_tool_evidence FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- A trusted receipt adapter verifies destination evidence before insertion.
-- Publishing to the authorized diagnostic feed never changes execution.
CREATE FUNCTION agent_publish_tool_evidence() RETURNS trigger LANGUAGE plpgsql AS $body$
DECLARE
  tree uuid;
BEGIN
  SELECT f.root_run_id INTO STRICT tree FROM agent_feeds f
    JOIN agent_runs r ON (r.organization,r.root_run_id)=(f.organization,f.root_run_id)
    WHERE f.organization=NEW.organization AND f.id=NEW.feed_id AND r.id=NEW.run_id FOR UPDATE OF f;
  INSERT INTO agent_feed_entries(organization,feed_id,position,event_id,root_run_id,run_id,
    session_id,step_sequence,event,visibility,payload_ref,provenance_ref,at)
    SELECT NEW.organization,NEW.feed_id,coalesce(max(position),0)+1,NEW.receipt_id,
      tree,NEW.run_id,NEW.session_id,NEW.sequence,'tool.evidence','diagnostic',NEW.body_ref,
      NEW.action_ref,clock_timestamp() FROM agent_feed_entries
      WHERE organization=NEW.organization AND feed_id=NEW.feed_id;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_emit_tool_evidence AFTER INSERT ON agent_tool_evidence
  FOR EACH ROW EXECUTE FUNCTION agent_publish_tool_evidence();


UPDATE agent_schema_version SET version = 40;

--- migration:down
DROP TABLE agent_tool_evidence,agent_tool_dispatches;
DROP FUNCTION agent_guard_dispatch(),agent_publish_tool_evidence();
DROP FUNCTION agent_control_run(agent_control_request,agent_control_authority,uuid,bigint,uuid,uuid);
DROP TRIGGER agent_guard_interrupted_step ON agent_steps;
DROP FUNCTION agent_check_interrupted_step();
DROP TABLE agent_run_controls;
DROP TYPE agent_control_authority,agent_control_request;
UPDATE agent_schema_version SET version = 39;

--- migration:end
