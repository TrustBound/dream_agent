import dream_agent/agent.{
  type AgentBinding, type ModelDefinition, get_agent, validate_agent,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn inspect_definition(
  binding: AgentBinding(services, input, output),
) -> Result(ModelDefinition, Error(AgentError)) {
  validate_agent(get_agent(binding))
}
