import dream_agent/agent.{type AgentBinding}
import dream_agent/execution.{
  type RunRequest, create_request, set_budget, set_input, set_limits,
}
import dream_agent/limit.{type Budget, type Limits}

pub fn ready_request(
  binding: AgentBinding(services, input, output),
  input: input,
  limits: Limits,
  budget: Budget,
) -> RunRequest(services, input, output) {
  create_request(agent: binding)
  |> set_input(input)
  |> set_limits(limits)
  |> set_budget(budget)
}
