CREATE FUNCTION pg_temp.migrate_pause(previous integer, resulting integer, transition integer,
 generation bigint, accepted boolean, decision integer) RETURNS agent_runs LANGUAGE sql AS $$
 SELECT agent_apply_workflow_migration(pg_temp.id(401),generation,
   ROW('red',pg_temp.id(transition),pg_temp.id(20000),pg_temp.id(previous),pg_temp.id(20003),
       'replacement',pg_temp.id(resulting),'sam',NULL,ARRAY[pg_temp.id(20018)],pg_temp.id(20019),
       pg_temp.id(20020),accepted,pg_temp.id(20021),pg_current_xact_id(),now())::agent_definition_transitions,
   ARRAY[ROW('red',pg_temp.id(transition),pg_temp.id(20000),pg_temp.id(20001),1,'["carried",null]')::agent_definition_receipts],
   ARRAY[ROW('red',pg_temp.id(transition),pg_temp.id(20000),pg_temp.id(decision),1,pg_temp.id(20025))::agent_definition_reviews])
$$;
