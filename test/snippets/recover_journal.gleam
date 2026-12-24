import dream_agent/error.{type AgentError}
import dream_agent/recovery.{type Recovery, type Snapshot, restore_run}
import dream_errors.{type Error}

pub fn recover_journal(
  committed: Snapshot(output),
) -> Result(Recovery(output), Error(AgentError)) {
  restore_run(committed)
}
