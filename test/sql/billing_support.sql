SET ROLE fixture_writer;
SET dream_agent.organization='red';
CREATE FUNCTION pg_temp.dispatch(member integer, attempt integer, cap integer, bound bigint, owner_id integer, generation bigint)
RETURNS boolean LANGUAGE plpgsql AS $$
DECLARE
  worker uuid := pg_temp.id(owner_id);
BEGIN
  PERFORM agent_start_step('red',pg_temp.id(member),worker,generation,'model_call',NULL,NULL,NULL,
    ARRAY[ROW(pg_temp.id(attempt),'script','cost')::agent_billable_dispatch]);
  PERFORM agent_admit_budgets('red',pg_temp.id(attempt),worker,generation,'catalog',
    ARRAY(SELECT ROW(id,scope,amount,unit,spend_mode,bound,NULL)::agent_budget_charge
      FROM agent_budgets WHERE id=pg_temp.id(cap)));
  RETURN true;
END
$$;
