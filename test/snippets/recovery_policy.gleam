import dream_agent/error.{type AgentError}
import dream_agent/recovery.{create_crash_threshold, get_crash_threshold}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn recovery_policy(configured: Int) -> Result(Int, Error(AgentError)) {
  use threshold <- try(create_crash_threshold(configured))
  Ok(get_crash_threshold(threshold))
}
