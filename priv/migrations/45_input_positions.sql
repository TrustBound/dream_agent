--- migration:up
-- The session lock orders these two histories independently of outgoing feeds.
CREATE TABLE agent_session_inputs (
  organization text NOT NULL,
  session_id uuid NOT NULL,
  source_ref uuid NOT NULL,
  source_item uuid NOT NULL,
  accepted_position bigint NOT NULL,
  PRIMARY KEY (organization,session_id,accepted_position),
  UNIQUE (organization,session_id,source_ref,source_item),
  FOREIGN KEY (organization,session_id) REFERENCES agent_sessions(organization,id)
);
CREATE INDEX agent_source_order ON agent_session_inputs
  (organization,session_id,source_ref,accepted_position);

CREATE TABLE agent_input_processing (
  organization text NOT NULL,
  session_id uuid NOT NULL,
  accepted_position bigint NOT NULL,
  processing_position bigint NOT NULL,
  disposition text NOT NULL,
  PRIMARY KEY (organization,session_id,processing_position),
  UNIQUE (organization,session_id,accepted_position),
  FOREIGN KEY (organization,session_id,accepted_position) REFERENCES agent_session_inputs
);

ALTER TABLE agent_session_inputs ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_session_inputs FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_session_inputs
  USING (organization=NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime'));
CREATE TRIGGER agent_session_inputs_preserve BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_session_inputs
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

ALTER TABLE agent_input_processing ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_input_processing FORCE ROW LEVEL SECURITY;
CREATE POLICY organization_wall ON agent_input_processing
  USING (organization=NULLIF(current_setting('dream_agent.organization',true),'')
    OR (current_user='agent_runtime' AND current_setting('dream_agent.scope',true)='runtime'));
CREATE TRIGGER agent_input_processing_preserve BEFORE UPDATE OR DELETE OR TRUNCATE ON agent_input_processing
  FOR EACH STATEMENT EXECUTE FUNCTION agent_preserve_fact();

CREATE FUNCTION agent_accept_input(
  tenant text, session_key uuid, origin_ref uuid, item_ref uuid
) RETURNS agent_session_inputs LANGUAGE plpgsql AS $body$
DECLARE
  receipt agent_session_inputs;
  next_position bigint;
BEGIN
  PERFORM 1 FROM agent_sessions WHERE organization=tenant AND id=session_key FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Session unavailable' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  SELECT * INTO receipt FROM agent_session_inputs WHERE organization=tenant AND session_id=session_key
    AND source_ref=origin_ref AND source_item=item_ref;
  IF FOUND THEN RETURN receipt; END IF;
  SELECT coalesce(max(accepted_position),0)+1 INTO next_position FROM agent_session_inputs
    WHERE organization=tenant AND session_id=session_key;
  INSERT INTO agent_session_inputs VALUES(tenant,session_key,origin_ref,item_ref,next_position)
    RETURNING * INTO STRICT receipt;
  RETURN receipt;
END
$body$;

-- Record the actual selection in the driver's transaction. Eligibility,
-- including resolution of a wait, belongs to the dispatcher.
CREATE FUNCTION agent_record_processing(
  tenant text, session_key uuid, accepted bigint, outcome text
) RETURNS agent_input_processing LANGUAGE plpgsql AS $body$
DECLARE
  receipt agent_input_processing;
  next_position bigint;
BEGIN
  PERFORM 1 FROM agent_sessions WHERE organization=tenant AND id=session_key FOR UPDATE;
  IF NOT FOUND OR NOT EXISTS (SELECT FROM agent_session_inputs
    WHERE organization=tenant AND session_id=session_key AND accepted_position=accepted) THEN
    RAISE EXCEPTION 'Accepted input unavailable' USING ERRCODE='object_not_in_prerequisite_state';
  END IF;
  SELECT * INTO receipt FROM agent_input_processing WHERE organization=tenant AND session_id=session_key
    AND accepted_position=accepted;
  IF FOUND THEN
    IF receipt.disposition IS DISTINCT FROM outcome THEN
      RAISE EXCEPTION 'Processing disposition changed' USING ERRCODE='object_not_in_prerequisite_state';
    END IF;
    RETURN receipt;
  END IF;
  SELECT coalesce(max(processing_position),0)+1 INTO next_position FROM agent_input_processing
    WHERE organization=tenant AND session_id=session_key;
  INSERT INTO agent_input_processing VALUES(tenant,session_key,accepted,next_position,outcome)
    RETURNING * INTO STRICT receipt;
  RETURN receipt;
END
$body$;

UPDATE agent_schema_version SET version = 45;

--- migration:down
DROP FUNCTION agent_record_processing(text,uuid,bigint,text);
DROP FUNCTION agent_accept_input(text,uuid,uuid,uuid);
DROP TABLE agent_input_processing;
DROP TABLE agent_session_inputs;
UPDATE agent_schema_version SET version = 44;

--- migration:end
