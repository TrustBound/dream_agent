import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition, type StoredInput, serialize_input}

pub fn persist_text(
  value: String,
  binding: AgentBinding(services, String, String),
  definition: Definition(String, String),
) -> StoredInput {
  serialize_input(value, binding, definition:)
}
