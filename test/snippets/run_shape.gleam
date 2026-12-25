import dream_agent/config.{create_agent_capacity, create_positive_depth}
import dream_agent/error.{type AgentError}
import dream_agent/limit.{
  type Shape, MaxDepth, apply_limits, create_limits, set_max_concurrent_agents,
  set_max_depth, set_max_turns,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn run_shape(
  depth depth: Int,
  agents agents: Int,
  turns turns: Int,
) -> Result(Shape, Error(AgentError)) {
  use capacity <- try(create_agent_capacity(agents))
  use levels <- try(create_positive_depth(depth))
  let defaults =
    create_limits()
    |> set_max_depth(MaxDepth(levels))
    |> set_max_concurrent_agents(capacity)
  Ok(create_limits() |> set_max_turns(turns) |> apply_limits(defaults))
}
