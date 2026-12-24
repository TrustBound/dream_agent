//// Compare authorized run snapshots without assigning goals or invoking judges.
//// Each harness supplies its own typed inputs, observations and evaluator identity.

import dream_agent/config.{type Pin}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type Run}
import dream_agent/goal.{type Assessment, type GoalRef, type GoalResult}
import dream_agent/identity.{type RunId, type RunVersion}
import dream_agent/outcome.{
  type ExecutionSummary, type RunStatus, Completed, Finished, TextOutput,
  outcome_to_summary,
}
import dream_errors.{type Error}
import gleam/list.{reverse}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}
import gleam/string.{contains}

/// A set of typed examples for one harness.
pub opaque type Dataset(input) {
  /// Reverse insertion order allows adding a case in constant time.
  Dataset(name: String, cases: List(Example(input)))
}

/// Assertions supplied by the dataset author, independent of the observations.
pub type Expectation {
  /// A text assertion applies only to a completed, checked text result.
  Expectation(
    execution: ExecutionSummary,
    goal: GoalResult,
    containing: Option(String),
  )
}

/// An authorized snapshot and the evaluator recorded for this assessment.
pub type Observation(evaluator) {
  /// Use an optional identity when an assessment may be absent.
  Observation(run: Run, evaluator: evaluator)
}

/// A developer report for authorized readers. Errors can contain private data.
pub type Report(evaluator) {
  /// Each observation or typed failure stays in dataset order.
  Report(name: String, cases: List(CaseResult(evaluator)))
}

/// The expected results and the comparison for one example.
pub type CaseResult(evaluator) {
  /// Observation errors stay distinct from a failed run.
  CaseResult(
    name: String,
    expected: Expectation,
    result: Result(Comparison(evaluator), Error(AgentError)),
  )
}

/// Keep execution, goal assessment and optional text assertions independent.
pub type Comparison(evaluator) {
  /// A pending run has no terminal summary. The assessment is still available.
  Comparison(
    organization: String,
    run: RunId,
    version: RunVersion,
    pin: Pin,
    goal: Option(GoalRef),
    evaluator: evaluator,
    assessment: Assessment,
    execution: Option(ExecutionSummary),
    execution_matches: Bool,
    goal_matches: Bool,
    text_matches: Option(Bool),
  )
}

type Example(input) {
  Example(name: String, input: input, expected: Expectation)
}

/// Begin a dataset for typed input values.
///
/// ### Compare execution and a refund assessment <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/evaluate_refunds.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/evaluation.{
///   type Observation, type Report, Expectation, add_case, dataset, run_evaluation,
/// }
/// import dream_agent/goal.{Achieved, Unmet}
/// import dream_agent/outcome.{ExecutionCompleted, ExecutionFailed}
/// import dream_errors.{type Error}
/// import gleam/option.{None, Some}
///
/// pub fn evaluate_refunds(
///   observe: fn(String) -> Result(Observation(evaluator), Error(AgentError)),
/// ) -> Report(evaluator) {
///   dataset(name: "refunds")
///   |> add_case(
///     name: "declined",
///     input: "order A",
///     expect: Expectation(ExecutionCompleted, Unmet, Some("refund")),
///   )
///   |> add_case(
///     name: "confirmed before failure",
///     input: "order B",
///     expect: Expectation(ExecutionFailed, Achieved, None),
///   )
///   |> run_evaluation(observe)
/// }
/// ```
pub fn dataset(name name: String) -> Dataset(input) {
  Dataset(name, [])
}

/// Append a named example and independent expectations.
///
/// ### Compare execution and a refund assessment <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/evaluate_refunds.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/evaluation.{
///   type Observation, type Report, Expectation, add_case, dataset, run_evaluation,
/// }
/// import dream_agent/goal.{Achieved, Unmet}
/// import dream_agent/outcome.{ExecutionCompleted, ExecutionFailed}
/// import dream_errors.{type Error}
/// import gleam/option.{None, Some}
///
/// pub fn evaluate_refunds(
///   observe: fn(String) -> Result(Observation(evaluator), Error(AgentError)),
/// ) -> Report(evaluator) {
///   dataset(name: "refunds")
///   |> add_case(
///     name: "declined",
///     input: "order A",
///     expect: Expectation(ExecutionCompleted, Unmet, Some("refund")),
///   )
///   |> add_case(
///     name: "confirmed before failure",
///     input: "order B",
///     expect: Expectation(ExecutionFailed, Achieved, None),
///   )
///   |> run_evaluation(observe)
/// }
/// ```
pub fn add_case(
  dataset: Dataset(input),
  name name: String,
  input input: input,
  expect expected: Expectation,
) -> Dataset(input) {
  Dataset(dataset.name, [Example(name, input, expected), ..dataset.cases])
}

/// Compare each case against the observation returned for its input.
/// The harness supplies authorized snapshots and handles all execution policy.
///
/// ### Compare execution and a refund assessment <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/evaluate_refunds.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/evaluation.{
///   type Observation, type Report, Expectation, add_case, dataset, run_evaluation,
/// }
/// import dream_agent/goal.{Achieved, Unmet}
/// import dream_agent/outcome.{ExecutionCompleted, ExecutionFailed}
/// import dream_errors.{type Error}
/// import gleam/option.{None, Some}
///
/// pub fn evaluate_refunds(
///   observe: fn(String) -> Result(Observation(evaluator), Error(AgentError)),
/// ) -> Report(evaluator) {
///   dataset(name: "refunds")
///   |> add_case(
///     name: "declined",
///     input: "order A",
///     expect: Expectation(ExecutionCompleted, Unmet, Some("refund")),
///   )
///   |> add_case(
///     name: "confirmed before failure",
///     input: "order B",
///     expect: Expectation(ExecutionFailed, Achieved, None),
///   )
///   |> run_evaluation(observe)
/// }
/// ```
pub fn run_evaluation(
  dataset: Dataset(input),
  observe: fn(input) -> Result(Observation(evaluator), Error(AgentError)),
) -> Report(evaluator) {
  Report(dataset.name, walk_cases(reverse(dataset.cases), observe, []))
}

fn walk_cases(
  remaining: List(Example(input)),
  observe: fn(input) -> Result(Observation(evaluator), Error(AgentError)),
  results: List(CaseResult(evaluator)),
) -> List(CaseResult(evaluator)) {
  case remaining {
    [] -> reverse(results)
    [example, ..rest] -> {
      let value = compare_observation(observe(example.input), example.expected)
      let entry = CaseResult(example.name, example.expected, value)
      walk_cases(rest, observe, [entry, ..results])
    }
  }
}

fn compare_observation(
  observation: Result(Observation(evaluator), Error(AgentError)),
  expected: Expectation,
) -> Result(Comparison(evaluator), Error(AgentError)) {
  use sample <- try(observation)
  let run = sample.run
  let execution = get_execution(run.status)
  Ok(Comparison(
    organization: run.organization,
    run: run.id,
    version: run.version,
    pin: run.pin,
    goal: run.goal,
    evaluator: sample.evaluator,
    assessment: run.assessment,
    execution:,
    execution_matches: execution == Some(expected.execution),
    goal_matches: run.assessment.overall == expected.goal,
    text_matches: match_text(run.status, expected.containing),
  ))
}

fn get_execution(status: RunStatus) -> Option(ExecutionSummary) {
  case status {
    Finished(outcome) -> Some(outcome_to_summary(outcome))
    _ -> None
  }
}

fn match_text(status: RunStatus, containing: Option(String)) -> Option(Bool) {
  case status, containing {
    _, None -> None
    Finished(Completed(TextOutput(text))), Some(part) ->
      Some(contains(text, part))
    _, Some(_) -> Some(False)
  }
}
