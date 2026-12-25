BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
CREATE FUNCTION pg_temp.load_speaker(person text, selected integer, allowed boolean) RETURNS uuid LANGUAGE sql AS $$
  SELECT active_agent FROM agent_load_session_request(ROW('red',person,NULL,'{}')::agent_respondent,
    pg_temp.id(selected),ROW(pg_current_xact_id(),ROW('red','sam',NULL,'{}')::agent_respondent,
      pg_temp.id(38001),pg_temp.id(38030),allowed)::agent_session_authority)
$$;
SELECT pg_temp.verify(pg_temp.load_speaker('sam',38001,true)=pg_temp.id(38005),
  'authorized caller resolves the stored agent after restart');
SELECT pg_temp.reject($q$SELECT pg_temp.load_speaker('lee',38001,true)$q$,'42501');
SELECT pg_temp.reject($q$SELECT pg_temp.load_speaker('sam',38001,false)$q$,'42501');
SELECT pg_temp.reject($q$SELECT pg_temp.load_speaker('sam',38002,true)$q$,'42501');
SELECT pg_temp.verify((SELECT array_agg(i.accepted_position ORDER BY i.accepted_position)=ARRAY[1,3]::bigint[]
  FROM agent_session_inputs i LEFT JOIN agent_input_processing p USING(organization,session_id,accepted_position)
  WHERE i.organization='red' AND i.session_id=pg_temp.id(38001) AND p.processing_position IS NULL),
  'pending positions survive handoff and reconnect');
SELECT agent_use_organization('blue');
SELECT pg_temp.verify(pg_temp.load_speaker('sam',38001,true) IS NULL,'tenant scope hides the session');
COMMIT;
\echo Verified authorized session speaker after competing handoff and pending positions after reconnect
