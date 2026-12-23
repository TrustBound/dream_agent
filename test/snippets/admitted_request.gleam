import dream_agent/action.{type AttemptId}
import dream_agent/provider.{
  type Admission, type AttemptResult, type ModelEvent, type ModelRequest,
  type Provider, ModelAttempt, run_attempt,
}
import gleam/erlang/process.{type Subject}

pub fn admitted_request(
  request: ModelRequest,
  provider: Provider,
  admission: Admission(turn, budget),
  attempt: AttemptId,
  events: Subject(ModelEvent),
) -> AttemptResult(budget) {
  run_attempt(ModelAttempt(attempt, request), provider, admission, events:)
}
