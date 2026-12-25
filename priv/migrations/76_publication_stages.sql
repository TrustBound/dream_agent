--- migration:up
-- The plan reference identifies the immutable, protected publication request.
-- Keep the pass-through input separate from the encoded message body.
CREATE TABLE agent_publication_stages (
  organization text NOT NULL,
  session_id uuid NOT NULL,
  sequence bigint NOT NULL,
  run_id uuid NOT NULL,
  input_ref uuid NOT NULL,
  topic text NOT NULL,
  codec_version text NOT NULL,
  proposed uuid NOT NULL,
  PRIMARY KEY (organization,session_id,sequence),
  UNIQUE (organization,proposed),
  FOREIGN KEY (organization,session_id,sequence,run_id)
    REFERENCES agent_steps(organization,session_id,sequence,run_id)
);
CREATE TABLE agent_stage_messages (
  organization text NOT NULL,
  session_id uuid NOT NULL,
  sequence bigint NOT NULL,
  message_id uuid NOT NULL,
  authority_ref uuid NOT NULL,
  PRIMARY KEY (organization,session_id,sequence),
  FOREIGN KEY (organization,session_id,sequence) REFERENCES agent_publication_stages,
  FOREIGN KEY (organization,message_id) REFERENCES agent_topic_messages(organization,id)
);
ALTER TABLE agent_publication_stages ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_publication_stages FORCE ROW LEVEL SECURITY;
ALTER TABLE agent_stage_messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_stage_messages FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_publication_stages USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
CREATE POLICY organization_wall ON agent_stage_messages USING
  (organization=NULLIF(current_setting('dream_agent.organization',true),''));
-- The scoped runtime must see the admission to enforce the same guard.
CREATE POLICY runtime_check ON agent_publication_stages FOR SELECT USING
  (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime');
CREATE POLICY runtime_check ON agent_stage_messages FOR SELECT USING
  (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime');
CREATE TRIGGER agent_keep_publication_stage BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_publication_stages FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();
CREATE TRIGGER agent_keep_stage_message BEFORE UPDATE OR DELETE OR TRUNCATE
  ON agent_stage_messages FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

CREATE FUNCTION agent_start_publication_stage(tenant text, member uuid, worker uuid, claim bigint,
  expected uuid, slot text, plan_ref uuid, original uuid, channel text, codec text, candidate uuid)
RETURNS agent_steps LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  parent agent_runs;
  started agent_steps;
BEGIN
  parent := agent_lock_worker(tenant,member,worker,claim);
  IF parent.status <> 'running' OR parent.run_version IS DISTINCT FROM expected
    OR slot IS NULL OR plan_ref IS NULL THEN
    RAISE EXCEPTION 'Publication stage unavailable' USING ERRCODE='55000';
  END IF;
  started := agent_start_step(tenant,member,worker,claim,'workflow_step',NULL,slot,plan_ref,'{}');
  INSERT INTO agent_publication_stages VALUES(tenant,parent.session_id,started.sequence,
    member,original,channel,codec,candidate);
  RETURN started;
END
$body$;

CREATE FUNCTION agent_require_stage_message() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER AS $body$
BEGIN
  IF EXISTS (SELECT FROM agent_publication_stages p LEFT JOIN agent_stage_messages m
    USING (organization,session_id,sequence)
    WHERE (p.organization,p.session_id,p.sequence)=(NEW.organization,NEW.session_id,NEW.sequence)
    AND (m.message_id IS NULL OR NEW.result_ref IS DISTINCT FROM p.input_ref)) THEN
    RAISE EXCEPTION 'Missing publication or changed input' USING ERRCODE='55000';
  END IF;
  RETURN NEW;
END
$body$;
CREATE TRIGGER agent_check_stage_message BEFORE UPDATE OF state ON agent_steps
  FOR EACH ROW WHEN (NEW.kind='workflow_step' AND NEW.state='finished') EXECUTE FUNCTION agent_require_stage_message();

-- Under the current authority lock the adapter verifies the protected plan,
-- message fields, registered definition, publisher and recipients together.
CREATE FUNCTION agent_finish_publication_stage(tenant text, member uuid, worker uuid,
  claim bigint, expected uuid, slot text, plan_ref uuid, checked_in xid8, authority uuid,
  identity_key text, subject_key text, payload uuid, policy agent_window_mode,
  duration_ns numeric, targets agent_ordered_delivery[])
RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  parent agent_runs;
  stage agent_publication_stages;
  saved uuid;
BEGIN
  parent := agent_lock_worker(tenant,member,worker,claim);
  SELECT p.* INTO stage FROM agent_publication_stages p
    JOIN agent_steps s USING (organization,session_id,sequence,run_id)
    WHERE p.organization=tenant AND p.run_id=member AND s.workflow_key=slot
      AND s.definition_version=parent.definition_version AND s.payload_ref=plan_ref
      AND s.state='started' AND s.start_transaction<>pg_current_xact_id();
  IF NOT FOUND OR parent.status <> 'running' OR parent.run_version IS DISTINCT FROM expected
    OR checked_in IS DISTINCT FROM pg_current_xact_id() OR authority IS NULL OR targets IS NULL THEN
    RAISE EXCEPTION 'Current publication authority and admitted plan required' USING ERRCODE='55000';
  END IF;
  saved := agent_publish_in_window(tenant,stage.topic,identity_key,policy,duration_ns,
    stage.proposed,stage.codec_version,subject_key,payload,parent.agent_ref,member,targets);
  INSERT INTO agent_stage_messages VALUES(tenant,parent.session_id,stage.sequence,saved,authority);
  PERFORM agent_finish_step(tenant,member,worker,claim,stage.sequence,stage.input_ref,'{}','{}','{}','{}');
  RETURN saved;
END
$body$;
UPDATE agent_schema_version SET version=76;
--- migration:down
DROP FUNCTION agent_finish_publication_stage(text,uuid,uuid,bigint,uuid,text,uuid,xid8,uuid,text,text,uuid,agent_window_mode,numeric,agent_ordered_delivery[]);
DROP TRIGGER agent_check_stage_message ON agent_steps;
DROP FUNCTION agent_require_stage_message();
DROP FUNCTION agent_start_publication_stage(text,uuid,uuid,bigint,uuid,text,uuid,uuid,text,text,uuid);
DROP TABLE agent_stage_messages;
DROP TABLE agent_publication_stages;
UPDATE agent_schema_version SET version=75;
--- migration:end
