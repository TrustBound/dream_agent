import dream_agent/agent.{type Agent, format_input}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn question(
  definition: Agent(services, input, output),
  value: input,
) -> Result(String, Error(AgentError)) {
  format_input(definition, value)
}
