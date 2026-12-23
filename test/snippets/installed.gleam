import dream_agent/error.{type AgentError}
import dream_agent/migration.{validate_schema}
import dream_errors.{type Error}

pub fn installed(version: Int) -> Result(Nil, Error(AgentError)) {
  validate_schema(version)
}
