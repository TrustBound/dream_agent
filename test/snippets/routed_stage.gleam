import dream_agent/agent.{type Agent, type AgentBinding, agent}
import dream_agent/config.{type Branch, type Definition, add_route}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn routed_stage(
  classifier: AgentBinding(services, input, choice),
  definition: Definition(input, choice),
  select: fn(choice) -> Branch(services, input, output),
) -> Result(Agent(services, input, output), Error(AgentError)) {
  agent(name: "front_desk")
  |> add_route(using: classifier, definition:, to: select)
}
