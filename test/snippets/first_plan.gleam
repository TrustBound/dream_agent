import dream_agent/agent.{type Agent}
import dream_agent/error.{type AgentError}
import dream_agent/turn.{type Plan, create_state, get_plan}
import dream_errors.{type Error}

pub fn first_plan(
  agent: Agent(services, input, output),
  value: input,
  reference reference: String,
) -> Result(Plan(output), Error(AgentError)) {
  create_state(agent, input: value, reference:) |> get_plan
}
