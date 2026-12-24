//// Compare authorized run snapshots and optionally score checked outputs.
//// Each harness supplies its own typed inputs, observations and evaluator identity.

import dream_agent/config.{type Pin}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type Run}
import dream_agent/goal.{type Assessment, type GoalRef, type GoalResult}
import dream_agent/identity.{type RunId, type RunVersion}
import dream_agent/outcome.{
  type ExecutionSummary, type Output, type RunStatus, Completed, Finished,
  TextOutput, outcome_to_summary,
}
import dream_agent/provider.{type Model}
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

/// The judge configuration recorded for every case in a judged report.
pub type Judge {
  /// The harness chooses the model, its options and the exact rubric.
  Judge(name: String, model: Model, rubric: String)
}

/// Authorized input to the scoring adapter. Keep it out of public streams.
pub type JudgeInput(input) {
  /// Only a completed run has a checked output to score.
  JudgeInput(
    dataset: String,
    name: String,
    input: input,
    organization: String,
    run: RunId,
    version: RunVersion,
    pin: Pin,
    output: Output,
  )
}

/// A rating on the harness's own scale and the reason for that rating.
pub type Score(value) {
  /// A negative rating is still a successful evaluation.
  Score(value: value, reason: String)
}

/// Developer report for a named judge in dataset order.
pub type JudgedReport(reference, evaluator, value, failure) {
  /// Protect the rubric, model options, references, reasons and errors.
  JudgedReport(
    name: String,
    judge: Judge,
    cases: List(JudgedCase(reference, evaluator, value, failure)),
  )
}

/// Identify the input independently of the display name and observation.
pub type JudgedCase(reference, evaluator, value, failure) {
  /// A missing observation has no comparison or rating.
  JudgedCase(
    name: String,
    input_reference: reference,
    expected: Expectation,
    result: Result(
      JudgedComparison(evaluator, value, failure),
      Error(AgentError),
    ),
  )
}

/// Keep the original assessment and execution facts alongside the rating.
pub type JudgedComparison(evaluator, value, failure) {
  /// The judge cannot change the recorded observation.
  JudgedComparison(
    comparison: Comparison(evaluator),
    rating: Rating(value, failure),
  )
}

/// Distinguish skipped work from a score and an adapter error.
pub type Rating(value, failure) {
  /// The observed run did not yield a checked output.
  NoOutput
  /// The judge supplied both a value and a reason.
  Scored(score: Score(value))
  /// Preserve the typed adapter failure even when execution succeeded.
  JudgeFailed(error: Error(failure))
}

/// Immutable coordinates from a committed live run. Carry no message content.
pub type LiveSource {
  /// Capture the exact agent definition and run version when selecting work.
  LiveSource(organization: String, run: RunId, version: RunVersion, pin: Pin)
}

/// The harness selects work before any protected output is read.
pub type LiveEvaluation(budget, value, failure) {
  /// Authorize the judge and load a checked snapshot in the same scoped read.
  /// The scoring adapter admits and reconciles work against its own budget.
  LiveEvaluation(
    judge: Judge,
    budget: budget,
    select: fn(LiveSource) -> Bool,
    authorize: fn(LiveSource, Judge) -> Result(Run, Error(AgentError)),
    score: fn(budget, Judge, LiveSource, Output) ->
      Result(Score(value), Error(failure)),
  )
}

/// Private result of processing a live evaluation candidate.
pub type LiveResult(value, failure) {
  /// The selection policy declined the candidate before lookup.
  Excluded
  /// The authorized store could not supply the requested snapshot.
  UnavailableSource(reason: Error(AgentError))
  /// A different tenant, run, revision or definition was returned.
  ChangedSource
  /// A source with no checked output produces NoOutput and skips the judge.
  Evaluated(source: LiveSource, judge: Judge, rating: Rating(value, failure))
}

type Scoring(input, reference, evaluator, value, failure) {
  Scoring(
    dataset: String,
    judge: Judge,
    observe: fn(input) -> Result(Observation(evaluator), Error(AgentError)),
    identify: fn(input) -> reference,
    score: fn(Judge, JudgeInput(input)) -> Result(Score(value), Error(failure)),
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
  Report(
    dataset.name,
    walk_cases(reverse(dataset.cases), observe, run_case, []),
  )
}

/// Name the model and rubric used for a report.
///
/// ### Score a checked reply against a named rubric <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/score_reply.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/evaluation.{
///   type Judge, type JudgeInput, type JudgedReport, type Observation, type Score,
///   Expectation, add_case, dataset, judge, run_judged_evaluation,
/// }
/// import dream_agent/goal.{Unmet}
/// import dream_agent/outcome.{ExecutionCompleted}
/// import dream_agent/provider.{type Model}
/// import dream_errors.{type Error}
/// import gleam/option.{None}
///
/// pub fn score_reply(
///   model: Model,
///   observe: fn(String) -> Result(Observation(evaluator), Error(AgentError)),
///   identify: fn(String) -> reference,
///   score: fn(Judge, JudgeInput(String)) -> Result(Score(value), Error(failure)),
/// ) -> JudgedReport(reference, evaluator, value, failure) {
///   let reviewer =
///     judge(name: "clarity", model: model, rubric: "Does the reply explain why?")
///   dataset(name: "refunds")
///   |> add_case(
///     name: "declined",
///     input: "order A",
///     expect: Expectation(ExecutionCompleted, Unmet, None),
///   )
///   |> run_judged_evaluation(
///     observe,
///     judged_by: reviewer,
///     identify: identify,
///     score: score,
///   )
/// }
/// ```
pub fn judge(
  name name: String,
  model model: Model,
  rubric rubric: String,
) -> Judge {
  Judge(name, model, rubric)
}

/// Observe each input once and score its checked output when available.
/// Supply an authorized scoring adapter and a stable reference for each input.
/// The harness controls disclosure, admission and persistence.
///
/// ### Score a checked reply against a named rubric <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/score_reply.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/evaluation.{
///   type Judge, type JudgeInput, type JudgedReport, type Observation, type Score,
///   Expectation, add_case, dataset, judge, run_judged_evaluation,
/// }
/// import dream_agent/goal.{Unmet}
/// import dream_agent/outcome.{ExecutionCompleted}
/// import dream_agent/provider.{type Model}
/// import dream_errors.{type Error}
/// import gleam/option.{None}
///
/// pub fn score_reply(
///   model: Model,
///   observe: fn(String) -> Result(Observation(evaluator), Error(AgentError)),
///   identify: fn(String) -> reference,
///   score: fn(Judge, JudgeInput(String)) -> Result(Score(value), Error(failure)),
/// ) -> JudgedReport(reference, evaluator, value, failure) {
///   let reviewer =
///     judge(name: "clarity", model: model, rubric: "Does the reply explain why?")
///   dataset(name: "refunds")
///   |> add_case(
///     name: "declined",
///     input: "order A",
///     expect: Expectation(ExecutionCompleted, Unmet, None),
///   )
///   |> run_judged_evaluation(
///     observe,
///     judged_by: reviewer,
///     identify: identify,
///     score: score,
///   )
/// }
/// ```
pub fn run_judged_evaluation(
  dataset: Dataset(input),
  observe: fn(input) -> Result(Observation(evaluator), Error(AgentError)),
  judged_by reviewer: Judge,
  identify identify: fn(input) -> reference,
  score score: fn(Judge, JudgeInput(input)) ->
    Result(Score(value), Error(failure)),
) -> JudgedReport(reference, evaluator, value, failure) {
  let scoring = Scoring(dataset.name, reviewer, observe, identify, score)
  let cases = walk_cases(reverse(dataset.cases), scoring, run_judged_case, [])
  JudgedReport(dataset.name, reviewer, cases)
}

/// Process a live candidate outside its execution loop. Apply the caller's selection
/// before the scoped read. Never pass an unmatched snapshot to the scoring adapter.
///
/// ### Score an authorized live run <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/live_score.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/evaluation.{
///   type LiveEvaluation, type LiveResult, type LiveSource, run_sampled_evaluation,
/// }
///
/// pub fn score_live_run(
///   source: LiveSource,
///   plan: LiveEvaluation(budget, value, failure),
/// ) -> LiveResult(value, failure) {
///   run_sampled_evaluation(source, plan)
/// }
/// ```
pub fn run_sampled_evaluation(
  source: LiveSource,
  evaluation: LiveEvaluation(budget, value, failure),
) -> LiveResult(value, failure) {
  case evaluation.select(source) {
    False -> Excluded
    True -> authorize_sample(source, evaluation)
  }
}

fn authorize_sample(
  source: LiveSource,
  evaluation: LiveEvaluation(budget, value, failure),
) -> LiveResult(value, failure) {
  case evaluation.authorize(source, evaluation.judge) {
    Error(reason) -> UnavailableSource(reason)
    Ok(run) -> match_source(source, evaluation, run)
  }
}

fn match_source(
  source: LiveSource,
  evaluation: LiveEvaluation(budget, value, failure),
  run: Run,
) -> LiveResult(value, failure) {
  let actual = LiveSource(run.organization, run.id, run.version, run.pin)
  case actual == source {
    False -> ChangedSource
    True ->
      Evaluated(
        source,
        evaluation.judge,
        get_rating(source, evaluation, run.status),
      )
  }
}

fn get_rating(
  source: LiveSource,
  evaluation: LiveEvaluation(budget, value, failure),
  status: RunStatus,
) -> Rating(value, failure) {
  case status {
    Finished(Completed(output)) -> run_live_judge(source, evaluation, output)
    _ -> NoOutput
  }
}

fn run_live_judge(
  source: LiveSource,
  evaluation: LiveEvaluation(budget, value, failure),
  output: Output,
) -> Rating(value, failure) {
  case evaluation.score(evaluation.budget, evaluation.judge, source, output) {
    Ok(score) -> Scored(score)
    Error(reason) -> JudgeFailed(reason)
  }
}

fn walk_cases(
  remaining: List(Example(input)),
  context: context,
  evaluate: fn(context, Example(input)) -> entry,
  results: List(entry),
) -> List(entry) {
  case remaining {
    [] -> reverse(results)
    [example, ..rest] -> {
      let entry = evaluate(context, example)
      walk_cases(rest, context, evaluate, [entry, ..results])
    }
  }
}

fn run_case(
  observe: fn(input) -> Result(Observation(evaluator), Error(AgentError)),
  example: Example(input),
) -> CaseResult(evaluator) {
  let result = compare_observation(observe(example.input), example.expected)
  CaseResult(example.name, example.expected, result)
}

fn run_judged_case(
  scoring: Scoring(input, reference, evaluator, value, failure),
  example: Example(input),
) -> JudgedCase(reference, evaluator, value, failure) {
  let reference = scoring.identify(example.input)
  let result = run_judge(example, scoring)
  JudgedCase(example.name, reference, example.expected, result)
}

fn run_judge(
  example: Example(input),
  scoring: Scoring(input, reference, evaluator, value, failure),
) -> Result(JudgedComparison(evaluator, value, failure), Error(AgentError)) {
  use sample <- try(scoring.observe(example.input))
  let comparison = compare_sample(sample, example.expected)
  let rating = case sample.run.status {
    Finished(Completed(output)) ->
      run_scoring(example, sample.run, output, scoring)
    _ -> NoOutput
  }
  Ok(JudgedComparison(comparison, rating))
}

fn run_scoring(
  example: Example(input),
  run: Run,
  output: Output,
  scoring: Scoring(input, reference, evaluator, value, failure),
) -> Rating(value, failure) {
  let request =
    JudgeInput(
      scoring.dataset,
      example.name,
      example.input,
      run.organization,
      run.id,
      run.version,
      run.pin,
      output,
    )
  case scoring.score(scoring.judge, request) {
    Ok(score) -> Scored(score)
    Error(reason) -> JudgeFailed(reason)
  }
}

fn compare_observation(
  observation: Result(Observation(evaluator), Error(AgentError)),
  expected: Expectation,
) -> Result(Comparison(evaluator), Error(AgentError)) {
  use sample <- try(observation)
  Ok(compare_sample(sample, expected))
}

fn compare_sample(
  sample: Observation(evaluator),
  expected: Expectation,
) -> Comparison(evaluator) {
  let run = sample.run
  let execution = get_execution(run.status)
  Comparison(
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
  )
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
