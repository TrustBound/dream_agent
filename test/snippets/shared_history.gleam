import dream_access.{type AudienceAccess}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type Run}
import dream_agent/history.{type History, type Selection}
import dream_agent/sharing.{load_shared_history}
import dream_errors.{type Error}

pub fn shared_history(
  run: Run,
  journal: journal,
  read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
  audience: AudienceAccess,
) -> Result(History, Error(AgentError)) {
  load_shared_history(run, journal, read, for: audience)
}
