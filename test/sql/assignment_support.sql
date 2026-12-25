CREATE FUNCTION pg_temp.transfer() RETURNS agent_reassignment_authority LANGUAGE sql AS $$
  SELECT ROW(pg_current_xact_id(),ROW('red','manager',NULL,ARRAY[]::uuid[])::agent_respondent,
    ROW(pg_temp.id(10105),pg_temp.id(10106),pg_temp.id(10108),pg_temp.id(10109),
      'sam',pg_temp.id(10115))::agent_reassignment,
    pg_temp.id(10116),pg_temp.id(10106),'lee','reviewer',NULL,NULL,'allow')::agent_reassignment_authority
$$;
CREATE FUNCTION pg_temp.save_transfer(basis agent_reassignment_authority,event_key integer)
RETURNS agent_decision_records LANGUAGE sql AS $$
  SELECT agent_reassign_decision(basis.actor,basis.request,basis,pg_temp.id(10117),
    ARRAY[ROW(pg_temp.id(10118),'deny',pg_temp.id(10113),'2030-01-01 03:00+00')::agent_decision_timer],
    pg_temp.id(event_key))
$$;
