CREATE FUNCTION pg_temp.settle(receipt integer, cost bigint, conversion text, owner_id integer, claim bigint)
RETURNS agent_usage LANGUAGE sql AS $$
  SELECT agent_settle_charge('red',pg_temp.id(48000),pg_temp.id(owner_id),claim,
    ROW(pg_temp.id(receipt),pg_temp.id(48010),'late-usage',10,2,0,0,1,0,cost,'catalog',
        12,'credits',conversion)::agent_charge)
$$;
