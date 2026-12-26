--- migration:up
-- A request body holds the original wire ID, arguments, input-key map,
-- client modes and opaque state. Keep those bytes out of the audit index.
CREATE TABLE agent_mcp_inputs (
  organization text NOT NULL,
  request_ref uuid NOT NULL,
  attempt_id uuid NOT NULL,
  server_ref uuid NOT NULL,
  tool_ref uuid NOT NULL,
  predecessor uuid,
  opened_in xid8 NOT NULL DEFAULT pg_current_xact_id(),
  PRIMARY KEY(organization,request_ref),
  UNIQUE(organization,predecessor),
  FOREIGN KEY(organization,attempt_id) REFERENCES agent_action_attempts,
  FOREIGN KEY(organization,request_ref) REFERENCES agent_content_records
);
CREATE UNIQUE INDEX agent_mcp_first_input ON agent_mcp_inputs(organization,attempt_id)
  WHERE predecessor IS NULL;
CREATE TABLE agent_mcp_questions (
  organization text NOT NULL,
  request_ref uuid NOT NULL,
  decision_id uuid NOT NULL,
  PRIMARY KEY(organization,decision_id),
  FOREIGN KEY(organization,request_ref) REFERENCES agent_mcp_inputs,
  FOREIGN KEY(organization,decision_id) REFERENCES agent_decisions(organization,id)
);
CREATE INDEX agent_mcp_input_questions ON agent_mcp_questions(organization,request_ref);
CREATE TABLE agent_mcp_continuations (
  organization text NOT NULL,
  request_ref uuid NOT NULL,
  dispatch_ref uuid NOT NULL,
  admitted_in xid8 NOT NULL DEFAULT pg_current_xact_id(),
  PRIMARY KEY(organization,request_ref),
  UNIQUE(organization,dispatch_ref),
  FOREIGN KEY(organization,request_ref) REFERENCES agent_mcp_inputs,
  FOREIGN KEY(organization,dispatch_ref) REFERENCES agent_content_records
);
ALTER TABLE agent_mcp_inputs ADD FOREIGN KEY(organization,predecessor)
  REFERENCES agent_mcp_continuations(organization,dispatch_ref);
ALTER TABLE agent_mcp_inputs ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_mcp_inputs FORCE ROW LEVEL SECURITY;
ALTER TABLE agent_mcp_questions ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_mcp_questions FORCE ROW LEVEL SECURITY;
ALTER TABLE agent_mcp_continuations ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_mcp_continuations FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_mcp_inputs USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE POLICY organization_wall ON agent_mcp_questions USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE POLICY organization_wall ON agent_mcp_continuations USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE TRIGGER agent_keep_input BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_mcp_inputs FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_keep_input_question BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_mcp_questions FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_keep_input_claim BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_mcp_continuations FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

-- Check the original dispatch, not a display name or a provider call ID.
CREATE FUNCTION agent_lock_input_attempt(
  tenant text, member uuid, worker uuid, claim bigint, expected_version uuid, attempt uuid
) RETURNS agent_action_attempts LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  selected agent_runs;
  original agent_action_attempts;
BEGIN
  selected := agent_lock_worker(tenant,member,worker,claim);
  SELECT a.* INTO original FROM agent_action_attempts a
    JOIN agent_steps s USING(organization,run_id,session_id,sequence)
    JOIN agent_content_bodies b ON (b.organization,b.reference)=(a.organization,a.details_ref)
    WHERE (a.organization,a.run_id,a.session_id,a.attempt_id)=(tenant,member,selected.session_id,attempt)
      AND s.state='started' AND s.kind='tool_call' AND s.start_transaction<>pg_current_xact_id()
    FOR SHARE OF s,b;
  IF NOT FOUND OR selected.run_version IS DISTINCT FROM expected_version THEN
    RAISE EXCEPTION 'Expected the live original MCP invocation' USING ERRCODE='55000';
  END IF;
  RETURN original;
END
$body$;

-- Open every question with agent_open_decision and bind the resulting IDs
-- in the same transaction. The trusted adapter checks the payload mapping.
CREATE FUNCTION agent_save_mcp_inputs(
  tenant text, member uuid, worker uuid, claim bigint, expected_version uuid, attempt uuid,
  server_key uuid, tool_key uuid, request_body uuid, previous_dispatch uuid, decisions uuid[]
) RETURNS void LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  original agent_action_attempts;
  question uuid;
BEGIN
  original := agent_lock_input_attempt(tenant,member,worker,claim,expected_version,attempt);
  IF decisions IS NULL THEN
    RAISE EXCEPTION 'Supply the complete decision set' USING ERRCODE='22023';
  END IF;
  IF previous_dispatch IS NOT NULL AND NOT EXISTS (
    SELECT FROM agent_mcp_continuations c JOIN agent_mcp_inputs i USING(organization,request_ref)
      WHERE (c.organization,c.dispatch_ref,i.attempt_id,i.server_ref,i.tool_ref)=
            (tenant,previous_dispatch,attempt,server_key,tool_key)
        AND c.admitted_in<>pg_current_xact_id()) THEN
    RAISE EXCEPTION 'Unrelated MCP continuation' USING ERRCODE='55000';
  END IF;
  PERFORM FROM agent_content_bodies WHERE organization=tenant AND reference=request_body FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Missing MCP request state' USING ERRCODE='55000';
  END IF;
  INSERT INTO agent_mcp_inputs(organization,request_ref,attempt_id,server_ref,tool_ref,predecessor)
    VALUES(tenant,request_body,attempt,server_key,tool_key,previous_dispatch);
  FOREACH question IN ARRAY decisions LOOP
    PERFORM FROM agent_decisions d JOIN agent_decision_records h
      ON (h.organization,h.decision_id)=(d.organization,d.id)
      JOIN agent_content_bodies b ON (b.organization,b.reference)=(d.organization,d.subject_ref)
      WHERE (d.organization,d.run_id,d.id,d.action_ref,d.revision)=
            (tenant,member,question,original.action_ref,original.revision)
        AND d.kind='question' AND d.status='open' AND h.action='opened'
        AND h.recorded_transaction=pg_current_xact_id() FOR SHARE OF d,b;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Unrelated MCP question' USING ERRCODE='55000';
    END IF;
    INSERT INTO agent_mcp_questions VALUES(tenant,request_body,question);
  END LOOP;
  PERFORM agent_lock_worker(tenant,member,worker,claim);
END
$body$;

CREATE TYPE agent_mcp_answer AS (decision_id uuid, effective_version uuid, answer_ref uuid);

-- Compare the exact consumed answer set with the authorized private snapshot.
-- The adapter authenticates the endpoint and commits current dispatch authority
-- and budget in this transaction. Only the winning commit may send the request.
CREATE FUNCTION agent_claim_mcp_continuation(
  tenant text, member uuid, worker uuid, claim bigint, expected_version uuid, attempt uuid,
  server_key uuid, tool_key uuid, request_body uuid, replies agent_mcp_answer[], dispatch_body uuid
) RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  original agent_action_attempts;
  reply agent_mcp_answer;
  selected agent_runs;
BEGIN
  original := agent_lock_input_attempt(tenant,member,worker,claim,expected_version,attempt);
  IF EXISTS (SELECT FROM agent_mcp_continuations WHERE organization=tenant AND request_ref=request_body)
    THEN RETURN false; END IF;
  SELECT * INTO STRICT selected FROM agent_runs WHERE organization=tenant AND id=member;
  PERFORM FROM agent_mcp_inputs i
    JOIN agent_content_bodies r ON (r.organization,r.reference)=(i.organization,i.request_ref)
    JOIN agent_content_bodies b ON (b.organization,b.reference)=(i.organization,dispatch_body)
    WHERE (i.organization,i.request_ref,i.attempt_id,i.server_ref,i.tool_ref)=
          (tenant,request_body,attempt,server_key,tool_key)
      AND i.opened_in<>pg_current_xact_id() FOR SHARE OF r,b;
  IF NOT FOUND OR selected.status<>'running' OR replies IS NULL OR
      cardinality(replies)<>(SELECT count(*) FROM agent_mcp_questions
        WHERE organization=tenant AND request_ref=request_body) OR
      cardinality(replies)<>(SELECT count(DISTINCT decision_id) FROM unnest(replies)) THEN
    RAISE EXCEPTION 'Incomplete or changed MCP request' USING ERRCODE='55000';
  END IF;
  FOREACH reply IN ARRAY replies LOOP
    PERFORM FROM agent_mcp_questions q
      JOIN agent_decisions d ON (d.organization,d.id)=(q.organization,q.decision_id)
      JOIN agent_decision_records h ON (h.organization,h.decision_id)=(d.organization,d.id)
      JOIN agent_steps s ON (s.organization,s.run_id,s.session_id,s.sequence)=
        (h.organization,h.opened_run_id,h.opened_session_id,h.opened_step)
      JOIN agent_content_bodies b ON (b.organization,b.reference)=(d.organization,d.answer_ref)
      JOIN agent_content_bodies p ON (p.organization,p.reference)=(d.organization,d.subject_ref)
      WHERE (q.organization,q.request_ref,d.run_id,d.id,d.version,d.answer_ref,d.action_ref,d.revision)=
            (tenant,request_body,member,reply.decision_id,reply.effective_version,reply.answer_ref,
             original.action_ref,original.revision)
        AND h.action='opened' AND d.status='closed' AND d.outcome='answered'
        AND s.kind='decision' AND s.state='finished' AND s.result_ref=d.answer_ref
      FOR SHARE OF d,b,p;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Stale or unavailable MCP answer' USING ERRCODE='55000';
    END IF;
  END LOOP;
  INSERT INTO agent_mcp_continuations(organization,request_ref,dispatch_ref)
    VALUES(tenant,request_body,dispatch_body);
  PERFORM agent_lock_worker(tenant,member,worker,claim);
  RETURN true;
END
$body$;

UPDATE agent_schema_version SET version=92;
--- migration:down
DROP FUNCTION agent_claim_mcp_continuation(text,uuid,uuid,bigint,uuid,uuid,uuid,uuid,uuid,agent_mcp_answer[],uuid);
DROP TYPE agent_mcp_answer;
DROP FUNCTION agent_save_mcp_inputs(text,uuid,uuid,bigint,uuid,uuid,uuid,uuid,uuid,uuid,uuid[]);
DROP FUNCTION agent_lock_input_attempt(text,uuid,uuid,bigint,uuid,uuid);
DROP TABLE agent_mcp_questions,agent_mcp_continuations,agent_mcp_inputs;
UPDATE agent_schema_version SET version=91;
--- migration:end
