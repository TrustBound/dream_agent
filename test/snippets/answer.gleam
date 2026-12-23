import dream_agent/agent.{type Agent, parse_output}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn answer(
  definition: Agent(services, input, output),
  raw: String,
) -> Result(output, Error(AgentError)) {
  parse_output(definition, raw)
}
