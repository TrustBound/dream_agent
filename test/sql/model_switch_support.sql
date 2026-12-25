CREATE FUNCTION pg_temp.route(original_model text, destination integer, step_number bigint)
RETURNS agent_fallback_target LANGUAGE sql AS $$
  SELECT ROW('red',pg_temp.id(45000),pg_temp.id(45002),step_number,
    ROW(pg_temp.id(45010),'source',original_model)::agent_billable_dispatch,
    ROW(pg_temp.id(destination),'replacement','writer')::agent_billable_dispatch,
    pg_temp.id(45020),pg_temp.id(45021))::agent_fallback_target
$$;
CREATE FUNCTION pg_temp.grant_route(target agent_fallback_target, permitted boolean)
RETURNS agent_fallback_grant LANGUAGE sql AS $$
  SELECT ROW(pg_current_xact_id(),permitted,pg_temp.id(45022),target,'catalog',
    ARRAY[ROW(id,scope,amount,unit,spend_mode,amount,NULL)::agent_budget_charge])::agent_fallback_grant
    FROM agent_budgets WHERE id=pg_temp.id(45030)
$$;
CREATE FUNCTION pg_temp.admit_route(target agent_fallback_target, owner integer, generation bigint)
RETURNS agent_model_switches LANGUAGE sql AS $$
  SELECT agent_start_fallback(target,pg_temp.id(owner),generation,pg_temp.grant_route(target,true))
$$;
