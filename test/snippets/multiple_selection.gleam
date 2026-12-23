import dream_agent/error.{type AgentError}
import dream_agent/schema.{boolean_schema, parse_input}
import dream_errors.{type Error}

pub fn multiple_selection(raw: String) -> Result(Bool, Error(AgentError)) {
  parse_input(raw, using: boolean_schema())
}
