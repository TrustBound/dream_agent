import dream_agent/limit.{
  type AgentCounting, type Limits, type Shape, apply_limits, set_agent_counting,
}

pub fn agent_counting(
  run: Limits,
  defaults: Limits,
  counting: AgentCounting,
) -> Shape {
  run |> set_agent_counting(counting) |> apply_limits(defaults)
}
