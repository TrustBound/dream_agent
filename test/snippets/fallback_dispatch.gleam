import dream_access.{type AudienceAccess}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type Selection, run_fallback_attempt}
import dream_agent/provider.{
  type Admission, type AttemptResult, type ModelAttempt, type ModelEvent,
  type Provider,
}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn fallback_dispatch(
  destination: ModelAttempt,
  provider: Provider,
  admission: Admission(turn, budget),
  journal: journal,
  read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
  audience: AudienceAccess,
  events: Subject(ModelEvent),
) -> AttemptResult(budget) {
  run_fallback_attempt(
    destination,
    provider,
    admission,
    journal:,
    read:,
    for: audience,
    events:,
  )
}
