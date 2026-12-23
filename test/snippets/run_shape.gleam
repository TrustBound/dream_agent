import dream_agent/limit.{
  type Shape, apply_limits, create_limits, set_max_concurrent_agents,
  set_max_depth, set_max_turns,
}

pub fn run_shape(
  depth depth: Int,
  agents agents: Int,
  turns turns: Int,
) -> Shape {
  let defaults =
    create_limits() |> set_max_depth(depth) |> set_max_concurrent_agents(agents)
  create_limits() |> set_max_turns(turns) |> apply_limits(defaults)
}
