//// Race two separately admitted provider attempts under an application clock.
//// Only the selected result can advance the pending turn.

import dream_agent/action.{type AttemptId}
import dream_agent/error.{type AgentError}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/outcome.{AttemptConflict, ModelStepMismatch, ModelTaskFailed}
import dream_agent/provider.{
  type Admission, type AttemptResult, type ModelAttempt, type ModelEvent,
  type Provider, run_observed_attempt,
}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

/// A separately identified, currently authorized request and gate.
/// At admission recheck ownership, access, budgets and the exact request.
pub type Candidate(turn, budget) {
  /// Use fresh authorized portable messages for the second request.
  Candidate(
    attempt: ModelAttempt,
    provider: Provider,
    admission: Admission(turn, budget),
  )
}

/// The harness manages its timer and durable accounting.
/// Record the selection and cancellation intent atomically. Reconcile the
/// other attempt by ID even if its worker was killed during settlement.
pub type HedgeControl {
  /// The clock sends Nil at the configured delay. Register it promptly.
  HedgeControl(
    arm: fn(Subject(Nil)) -> Result(Nil, Error(AgentError)),
    select: fn(AttemptId, Option(AttemptId)) -> Result(Nil, Error(AgentError)),
    reconcile: fn(AttemptId) -> Result(Nil, Error(AgentError)),
  )
}

/// A selected stream may still terminate in failure. Never switch again.
pub type HedgeResult(budget) {
  /// Apply only a confirmed successful result.
  Selected(attempt: AttemptId, result: AttemptResult(budget))
  /// Neither attempt produced output. Preserve every recorded failure.
  NoOutput(
    primary: AttemptResult(budget),
    secondary: Option(AttemptResult(budget)),
  )
}

type Race(budget) {
  Finished(result: Result(HedgeResult(budget), Error(AgentError)))
  Failed
}

/// Start a primary attempt and race a secondary only on the supplied signal.
/// Select the first private delta or successful non-streaming response.
/// Recover interrupted or uncertain calls from the journal before any replay.
///
/// ### Start a hedge on a controlled signal <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/race.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/hedge.{
///   type Candidate, type HedgeControl, type HedgeResult, run_hedge,
/// }
/// import dream_errors.{type Error}
///
/// pub fn race(
///   primary: Candidate(turn, budget),
///   secondary: Candidate(turn, budget),
///   control: HedgeControl,
/// ) -> Result(HedgeResult(budget), Error(AgentError)) {
///   run_hedge(primary, secondary, control:)
/// }
/// ```
pub fn run_hedge(
  primary: Candidate(turn, budget),
  secondary: Candidate(turn, budget),
  control control: HedgeControl,
) -> Result(HedgeResult(budget), Error(AgentError)) {
  use Nil <- try(validate_attempts(primary.attempt, secondary.attempt))
  let first = #(primary.attempt.id, primary)
  let second = #(secondary.attempt.id, secondary)
  case run_race(first, second, control, dispatch) {
    Finished(result) -> result
    Failed -> Error(create_error(ModelTaskFailed))
  }
}

fn validate_attempts(primary: ModelAttempt, secondary: ModelAttempt) {
  case primary.id == secondary.id {
    True -> Error(create_error(AttemptConflict))
    False ->
      validate_request(
        primary.request.output,
        secondary.request.state,
        secondary.request.output,
      )
  }
}

fn validate_request(expected, state, output) {
  case #(state, output) == #(None, expected) {
    True -> Ok(Nil)
    False -> Error(create_error(ModelStepMismatch))
  }
}

fn dispatch(
  candidate: Candidate(turn, budget),
  events: Subject(ModelEvent),
  observer: Subject(Nil),
) {
  run_observed_attempt(
    candidate.attempt,
    candidate.provider,
    candidate.admission,
    events,
    Some(observer),
  )
}

@external(erlang, "dream_agent_hedge_ffi", "run")
fn run_race(
  first: #(AttemptId, a),
  second: #(AttemptId, a),
  control: HedgeControl,
  execute: fn(a, Subject(ModelEvent), Subject(Nil)) -> AttemptResult(b),
) -> Race(b)
