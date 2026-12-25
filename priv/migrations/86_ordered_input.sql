--- migration:up
-- Use only for ordinary input. A wake resolving a wait needs its own
-- eligibility check. Call inside the transaction applying the input.
CREATE TYPE agent_input_selection AS (
  receipt agent_input_processing, replayed boolean
);
CREATE FUNCTION agent_process_ordered_input(
  tenant text, session_key uuid, origin_ref uuid, item_ref uuid, outcome text
) RETURNS agent_input_selection LANGUAGE plpgsql SECURITY INVOKER AS $body$
DECLARE
  ordering text;
  accepted bigint;
  prior boolean;
BEGIN
  SELECT input_order INTO STRICT ordering FROM agent_sessions
    WHERE organization=tenant AND id=session_key FOR UPDATE;
  SELECT accepted_position INTO STRICT accepted FROM agent_session_inputs
    WHERE organization=tenant AND session_id=session_key AND source_ref=origin_ref AND source_item=item_ref;
  prior := EXISTS (SELECT FROM agent_input_processing p
      WHERE p.organization=tenant AND p.session_id=session_key AND p.accepted_position=accepted);
  IF NOT prior AND EXISTS (
      SELECT FROM agent_session_inputs i WHERE i.organization=tenant AND i.session_id=session_key
        AND i.accepted_position<accepted AND (ordering='shared' OR i.source_ref=origin_ref)
        AND NOT EXISTS (SELECT FROM agent_input_processing p
          WHERE (p.organization,p.session_id,p.accepted_position)=(tenant,session_key,i.accepted_position))
    ) THEN
    RETURN NULL;
  END IF;
  RETURN ROW(agent_record_processing(tenant,session_key,accepted,outcome),prior)::agent_input_selection;
END
$body$;
UPDATE agent_schema_version SET version = 86;

--- migration:down
DROP FUNCTION agent_process_ordered_input(text,uuid,uuid,uuid,text);
DROP TYPE agent_input_selection;
UPDATE agent_schema_version SET version = 85;

--- migration:end
