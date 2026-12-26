//// A named check records its typed verdict before the next stage can run.
//// The application supplies a reversible result codec and a journal bound
//// to the current authorized invocation.

import dream_agent/application.{
  type Application, type Journal, Applied, Interrupted, Waiting,
  run_application_step,
}
import dream_agent/error.{type AgentError}
import dream_agent/outcome.{type Outcome, Refused}
import dream_agent/worker.{type MemoryBudget, type WorkerPolicy, type WorkerStop}
import dream_agent/workflow.{type StepKey}
import dream_errors.{type Error}
import gleam/option.{type Option}
import gleam/result.{map, try}

/// A deliberate verdict from a named application check.
pub type Refusal {
  /// Describe the refusal separately from provider and storage errors.
  Refusal(message: String)
}

/// The downstream value exists only after an accepted verdict.
pub type CheckResult(value) {
  /// The next operation received the accepted value.
  Continued(value)
  /// Finish execution with this refusal without scheduling another stage.
  Declined(Outcome)
  /// Preserve the original attempt until it is reconciled.
  Pending
  /// The worker stopped without committing a verdict.
  Stopped(WorkerStop)
}

/// Supply a continuation that resolves its own recorded effects on replay.
/// A committed refusal bypasses the continuation even after a restart.
///
/// ### Continue only with an accepted value <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/check_document.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/application.{type Application, type Journal}
/// import dream_agent/check.{type CheckResult, type Refusal, run_check}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/worker.{type WorkerPolicy}
/// import dream_agent/workflow.{type StepKey}
/// import dream_errors.{type Error}
/// import gleam/option.{None}
///
/// pub fn check_document(
///   rule: Application(String, Result(String, Refusal)),
///   text: String,
///   key: StepKey,
///   journal: Journal,
///   policy: WorkerPolicy,
///   next: fn(String) -> Result(value, Error(AgentError)),
/// ) -> Result(CheckResult(value), Error(AgentError)) {
///   run_check(rule, input: text, key:, journal:, policy:, override: None, next:)
/// }
/// ```
pub fn run_check(
  rule: Application(input, Result(output, Refusal)),
  input input: input,
  key key: StepKey,
  journal journal: Journal,
  policy policy: WorkerPolicy,
  override override: Option(MemoryBudget),
  next next: fn(output) -> Result(value, Error(AgentError)),
) -> Result(CheckResult(value), Error(AgentError)) {
  use progress <- try(run_application_step(
    rule,
    key:,
    input:,
    journal:,
    policy:,
    override:,
  ))
  apply_verdict(progress, next)
}

fn apply_verdict(progress, next) {
  case progress {
    Applied(Ok(value)) -> map(next(value), Continued)
    Applied(Error(Refusal(message))) -> Ok(Declined(Refused(message)))
    Waiting -> Ok(Pending)
    Interrupted(reason) -> Ok(Stopped(reason))
  }
}
