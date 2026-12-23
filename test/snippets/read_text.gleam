import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{
  type Definition, type StoredOutput, deserialize_output,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn read_text(
  value: StoredOutput,
  binding: AgentBinding(services, String, String),
  definition: Definition(String, String),
) -> Result(String, Error(AgentError)) {
  deserialize_output(value, binding, definition:)
}
