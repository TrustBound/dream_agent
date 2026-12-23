import dream_agent/error.{type AgentError}
import dream_agent/migration.{type Copy, build_copies}
import dream_errors.{type Error}
import gleam/time/timestamp.{type Timestamp}

pub fn planned(
  names: List(String),
  at now: Timestamp,
) -> Result(List(Copy), Error(AgentError)) {
  build_copies(names, at: now)
}
