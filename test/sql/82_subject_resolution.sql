GRANT SELECT,INSERT ON agent_subject_sessions TO agent_runtime;
GRANT INSERT ON agent_session_inputs TO agent_runtime;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
CREATE FUNCTION pg_temp.queue_subject(n integer, subject_key text, source_key integer)
RETURNS uuid LANGUAGE plpgsql AS $$
BEGIN
  PERFORM agent_lock_publication('red','mapped',n::text);
  RETURN agent_save_ordered_publication('red','mapped',n::text,NULL,pg_temp.id(n),
    'v1',subject_key,pg_temp.id(n+1),pg_temp.id(82002),NULL,
    ARRAY[ROW(pg_temp.id(n+2),pg_temp.id(82003),NULL,pg_temp.id(source_key))::agent_ordered_delivery]);
END
$$;
SELECT pg_temp.queue_subject(82010,'same',82004);
SELECT pg_temp.queue_subject(82020,'same',82005);
SELECT pg_temp.queue_subject(82030,'other',82004);
SELECT pg_temp.queue_subject(82040,NULL,82004);
SELECT pg_temp.queue_subject(82050,NULL,82004);
COMMIT;
BEGIN;
SET LOCAL ROLE fixture_writer;
SELECT agent_use_organization('red');
CREATE FUNCTION pg_temp.resolve_subject(n integer, ordering text, permitted boolean) RETURNS uuid LANGUAGE sql AS $$
  SELECT agent_resolve_delivery_session('red',pg_temp.id(n+2),pg_temp.id(n+3),'lee',ordering,
    pg_current_xact_id(),pg_temp.id(82006),permitted)
$$;
SELECT pg_temp.reject($q$SELECT pg_temp.resolve_subject(82010,'shared',false)$q$,'42501');
SELECT pg_temp.verify(pg_temp.resolve_subject(82010,'per_source',true)=pg_temp.id(82013),'create mapped session');
SELECT pg_temp.verify(pg_temp.resolve_subject(82020,'shared',true)=pg_temp.id(82013),'reuse existing mapping');
SELECT pg_temp.verify(pg_temp.resolve_subject(82020,NULL,true)=pg_temp.id(82013),'same delivery replays');
SELECT pg_temp.verify((SELECT input_order='per_source' FROM agent_sessions WHERE id=pg_temp.id(82013))
  AND (SELECT array_agg(source_ref ORDER BY accepted_position)=ARRAY[pg_temp.id(82004),pg_temp.id(82005)]
    FROM agent_session_inputs WHERE session_id=pg_temp.id(82013)), 'preserve order and both original sources');
SELECT pg_temp.verify(pg_temp.resolve_subject(82030,NULL,true)=pg_temp.id(82033),'distinct subject');
SELECT pg_temp.verify((SELECT input_order='shared' FROM agent_sessions WHERE id=pg_temp.id(82033)),'shared when omitted');
SELECT pg_temp.verify(pg_temp.resolve_subject(82040,NULL,true)=pg_temp.id(82043),'fresh without subject');
SELECT pg_temp.verify(pg_temp.resolve_subject(82050,NULL,true)=pg_temp.id(82053),'independent without subject');
SET LOCAL dream_agent.organization='blue';
SELECT pg_temp.reject($q$SELECT pg_temp.resolve_subject(82010,NULL,true)$q$,'P0002');
ROLLBACK;
