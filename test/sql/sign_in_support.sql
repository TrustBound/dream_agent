CREATE FUNCTION pg_temp.state_check(browser integer DEFAULT 47001,binding integer DEFAULT 47002,payload integer DEFAULT 47003)
RETURNS agent_mcp_state_check LANGUAGE sql AS $$
  SELECT ROW('red','lee',pg_temp.id(47000),pg_temp.id(browser),pg_temp.id(binding),pg_temp.id(payload),
    pg_current_xact_id(),true)::agent_mcp_state_check
$$;
