import dream_agent/error.{type AgentError}
import dream_agent/migration.{run_command}
import dream_errors.{type Error}

pub fn command_copy(folder: String) -> Result(List(String), Error(AgentError)) {
  run_command(["copy", "--to", folder])
}
