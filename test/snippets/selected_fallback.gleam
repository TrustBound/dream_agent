import dream_access.{type AudienceAccess}
import dream_agent/action.{type AttemptId}
import dream_agent/driver.{type FallbackStore, type ModelKey, run_fallback}
import dream_agent/error.{type AgentError}
import dream_agent/provider.{type AttemptResult, type ModelEvent}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}
import gleam/option.{type Option}

pub fn selected_fallback(
  key: ModelKey,
  store: FallbackStore(services, journal, turn, budget),
  audience: AudienceAccess,
  events: Subject(ModelEvent),
) -> Result(Option(#(AttemptId, AttemptResult(budget))), Error(AgentError)) {
  run_fallback(key, store, for: audience, events:)
}
