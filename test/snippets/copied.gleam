import dream_agent/error.{type AgentError}
import dream_agent/migration.{copy_migrations}
import dream_errors.{type Error}

pub fn copied(folder: String) -> Result(List(String), Error(AgentError)) {
  copy_migrations(folder)
}
