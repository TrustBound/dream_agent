//// Verify independent execution, goal and optional content comparisons.

import dream_access.{type AgentRef, create_agent_ref}
import dream_agent/config.{Pin}
import dream_agent/error.{type AgentError, AgentError}
import dream_agent/evaluation.{
  type Comparison, type Judge, type JudgeInput, type LiveEvaluation,
  type LiveSource, type Observation, type Score, CaseResult, ChangedSource,
  Evaluated, Excluded, Expectation, Judge, JudgeFailed, JudgeInput, JudgedCase,
  JudgedReport, LiveEvaluation, LiveSource, NoOutput, Observation, Report, Score,
  Scored, UnavailableSource, add_case, dataset, run_evaluation,
  run_judged_evaluation,
}
import dream_agent/execution.{type Run, ReaderId, Run, RunAudience, SharedOrder}
import dream_agent/goal.{
  type Assessment, type GoalResult, Achieved, Assessment, EvidenceRef, GoalRef,
  NotAssessed, PartiallyAchieved, RequirementRef, RequirementResult, Unknown,
  Unmet,
}
import dream_agent/identity.{DefinitionVersion, RunId, RunVersion, SessionId}
import dream_agent/outcome.{
  type Output, type RunStatus, Automatic, Completed, ExecutionCompleted,
  ExecutionFailed, Failed, Finished, JsonOutput, OwnershipLost, Ready,
  RunNotFound, TextOutput,
}
import dream_agent/provider.{type Model, Model, ModelOptions}
import dream_errors.{type Error, Invalid, NotFound, Unavailable}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{type Uuid, max, nil}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/json.{string, to_string}
import gleam/option.{None, Some}
import snippets/evaluate_refunds.{evaluate_refunds}

import snippets/live_score.{score_live_run}
import snippets/score_reply.{score_reply}

type JudgeFault {
  Offline
  UnexpectedRequest
}

type Order {
  FirstOrder
  SecondOrder
  MissingOrder
}

pub fn tests() -> TestSuite {
  describe("Dataset comparisons", [
    it(
      "keep restricted content out of the judge even if the result is ignored",
      fn() {
        // Arrange
        let signals = new_subject()
        let plan =
          LiveEvaluation(..live_plan(), score: fn(_, _, _, _) {
            send(signals, "judge")
            Ok(Score(True, "unexpected disclosure"))
          })
        let excluded =
          LiveEvaluation(..plan, select: fn(_) { False }, authorize: fn(_, _) {
            send(signals, "read")
            Ok(live_run())
          })
        let denied =
          LiveEvaluation(..plan, authorize: fn(_, _) { Error(missing()) })
        let changed =
          LiveEvaluation(..plan, authorize: fn(_, _) {
            Ok(Run(..live_run(), version: RunVersion(nil)))
          })
        // Act
        let _excluded = score_live_run(live_source(), excluded)
        let _denied = score_live_run(live_source(), denied)
        let _changed = score_live_run(live_source(), changed)
        send(signals, "complete")
        let actual = receive_forever(signals)
        // Assert
        actual
        |> should
        |> be_equal("complete")
        |> or_fail_with("Expected no excluded read or unauthorized score")
      },
    ),

    it(
      "score a checked output under the evaluation budget and preserve its origin",
      fn() {
        // Arrange
        let source = live_source()
        let plan = live_plan()
        // Act
        let actual = score_live_run(source, plan)
        // Assert
        actual
        |> should
        |> be_equal(Evaluated(
          source,
          reviewer(),
          Scored(Score(False, "No explanation")),
        ))
        |> or_fail_with(
          "Expected live sampling to score a checked output under the evaluation budget and preserve its origin",
        )
      },
    ),
    it("exclude an unselected candidate before reading its content", fn() {
      // Arrange
      let source = live_source()
      let plan =
        LiveEvaluation(
          ..live_plan(),
          select: fn(_) { False },
          authorize: fn(_, _) { Error(missing()) },
        )
      // Act
      let actual = score_live_run(source, plan)
      // Assert
      actual
      |> should
      |> be_equal(Excluded)
      |> or_fail_with(
        "Expected live sampling to exclude an unselected candidate before reading its content",
      )
    }),
    it("retain an authorization failure without asking the judge", fn() {
      // Arrange
      let source = live_source()
      let plan =
        LiveEvaluation(..live_plan(), authorize: fn(_, _) { Error(missing()) })
      // Act
      let actual = score_live_run(source, plan)
      // Assert
      actual
      |> should
      |> be_equal(UnavailableSource(missing()))
      |> or_fail_with(
        "Expected live sampling to retain an authorization failure without asking the judge",
      )
    }),
    it("withhold a mismatched organization from the live judge", fn() {
      // Arrange
      let source = live_source()
      let plan =
        LiveEvaluation(..live_plan(), authorize: fn(_, _) {
          Ok(Run(..live_run(), organization: "foreign"))
        })
      // Act
      let actual = score_live_run(source, plan)
      // Assert
      actual
      |> should
      |> be_equal(ChangedSource)
      |> or_fail_with(
        "Expected live sampling to withhold a mismatched organization from the live judge",
      )
    }),
    it("withhold a mismatched run from the live judge", fn() {
      // Arrange
      let source = live_source()
      let plan =
        LiveEvaluation(..live_plan(), authorize: fn(_, _) {
          Ok(Run(..live_run(), id: RunId(max)))
        })
      // Act
      let actual = score_live_run(source, plan)
      // Assert
      actual
      |> should
      |> be_equal(ChangedSource)
      |> or_fail_with(
        "Expected live sampling to withhold a mismatched run from the live judge",
      )
    }),
    it("withhold a mismatched version from the live judge", fn() {
      // Arrange
      let source = live_source()
      let plan =
        LiveEvaluation(..live_plan(), authorize: fn(_, _) {
          Ok(Run(..live_run(), version: RunVersion(nil)))
        })
      // Act
      let actual = score_live_run(source, plan)
      // Assert
      actual
      |> should
      |> be_equal(ChangedSource)
      |> or_fail_with(
        "Expected live sampling to withhold a mismatched version from the live judge",
      )
    }),
    it("withhold a mismatched definition from the live judge", fn() {
      // Arrange
      let source = live_source()
      let plan =
        LiveEvaluation(..live_plan(), authorize: fn(_, _) {
          Ok(
            Run(
              ..live_run(),
              pin: Pin(create_agent_ref(nil), DefinitionVersion("other")),
            ),
          )
        })
      // Act
      let actual = score_live_run(source, plan)
      // Assert
      actual
      |> should
      |> be_equal(ChangedSource)
      |> or_fail_with(
        "Expected live sampling to withhold a mismatched definition from the live judge",
      )
    }),
    it("skip a live run with no completed output", fn() {
      // Arrange
      let source = live_source()
      let plan =
        LiveEvaluation(..live_plan(), authorize: fn(_, _) {
          Ok(Run(..live_run(), status: Ready))
        })
      // Act
      let actual = score_live_run(source, plan)
      // Assert
      actual
      |> should
      |> be_equal(Evaluated(source, reviewer(), NoOutput))
      |> or_fail_with(
        "Expected live sampling to skip a live run with no completed output",
      )
    }),
    it("keep a judge error separate from the original run", fn() {
      // Arrange
      let source = live_source()
      let plan = LiveEvaluation(..live_plan(), budget: FirstOrder)
      // Act
      let actual = score_live_run(source, plan)
      // Assert
      actual
      |> should
      |> be_equal(Evaluated(
        source,
        reviewer(),
        JudgeFailed(Invalid("Unexpected source or budget", UnexpectedRequest)),
      ))
      |> or_fail_with(
        "Expected live sampling to keep a judge error separate from the original run",
      )
    }),
    it(
      "score a completed refusal to refund independently of the unmet goal",
      fn() {
        // Arrange
        let report = evaluate_refunds(observe)
        let assert [CaseResult(name, _, Ok(first)), _] = report.cases

        // Act
        let actual = #(
          name,
          first.execution,
          first.assessment.overall,
          first.execution_matches,
          first.goal_matches,
          first.text_matches,
        )

        // Assert
        actual
        |> should
        |> be_equal(#(
          "declined",
          Some(ExecutionCompleted),
          Unmet,
          True,
          True,
          Some(True),
        ))
        |> or_fail_with("A checked reply can explicitly report an unmet goal")
      },
    ),
    it("retain achievement even when execution subsequently fails", fn() {
      // Arrange
      let report = evaluate_refunds(observe)
      let assert [_, CaseResult(name, _, Ok(second))] = report.cases

      // Act
      let actual = #(
        name,
        second.execution,
        second.assessment.overall,
        second.execution_matches,
        second.goal_matches,
        second.text_matches,
      )

      // Assert
      actual
      |> should
      |> be_equal(#(
        "confirmed before failure",
        Some(ExecutionFailed),
        Achieved,
        True,
        True,
        None,
      ))
      |> or_fail_with(
        "Confirmed execution evidence must survive a later failure",
      )
    }),
    it(
      "preserve distinct evaluators and evidence for runs sharing a goal",
      fn() {
        // Arrange
        let report = evaluate_refunds(observe)
        let assert [CaseResult(_, _, Ok(first)), CaseResult(_, _, Ok(second))] =
          report.cases

        // Act
        let actual = #(
          #(first.run, first.goal, first.evaluator, first.assessment.evidence),
          #(
            second.run,
            second.goal,
            second.evaluator,
            second.assessment.evidence,
          ),
        )

        // Assert
        actual
        |> should
        |> be_equal(#(
          #(RunId(nil), Some(GoalRef(max)), create_agent_ref(nil), [
            EvidenceRef(nil),
          ]),
          #(RunId(max), Some(GoalRef(max)), create_agent_ref(max), [
            EvidenceRef(max),
          ]),
        ))
        |> or_fail_with(
          "A common goal must not collapse two historical observations",
        )
      },
    ),
    it(
      "keep one requirement's evidence separate from the overall finding",
      fn() {
        // Arrange
        let findings = [
          RequirementResult(RequirementRef(nil), Achieved, [EvidenceRef(max)]),
          RequirementResult(RequirementRef(max), Unmet, []),
        ]
        let sample =
          record(
            nil,
            Finished(Completed(TextOutput("refund sent"))),
            Assessment(PartiallyAchieved, findings, [EvidenceRef(nil)]),
          )

        // Act
        let actual = compare_sample(sample, PartiallyAchieved).assessment

        // Assert
        actual
        |> should
        |> be_equal(Assessment(PartiallyAchieved, findings, [EvidenceRef(nil)]))
        |> or_fail_with(
          "A refund receipt cannot settle the unanswered email requirement",
        )
      },
    ),
    it("reject a false achievement even if the text mentions refund", fn() {
      // Arrange
      let assert Ok(sample) = observe("order A")
      let comparison = compare_sample(sample, Achieved)

      // Act
      let actual = #(
        comparison.execution_matches,
        comparison.goal_matches,
        comparison.text_matches,
      )

      // Assert
      actual
      |> should
      |> be_equal(#(True, False, Some(True)))
      |> or_fail_with("A matching string cannot prove a refund")
    }),
    it("distinguish an inconclusive assessment from no assessment", fn() {
      // Arrange
      let sample = record(nil, Ready, Assessment(Unknown, [], []))
      let comparison = compare_sample(sample, NotAssessed)

      // Act
      let actual = #(
        comparison.execution,
        comparison.execution_matches,
        comparison.goal_matches,
        comparison.text_matches,
      )

      // Assert
      actual
      |> should
      |> be_equal(#(None, False, False, Some(False)))
      |> or_fail_with(
        "An unfinished sample has no terminal result and Unknown differs from NotAssessed",
      )
    }),
    it(
      "keep the goal match when a failed run misses the execution expectation",
      fn() {
        // Arrange
        let assert Ok(sample) = observe("order B")
        let comparison = compare_sample(sample, Achieved)

        // Act
        let actual = #(
          comparison.execution_matches,
          comparison.goal_matches,
          comparison.text_matches,
        )

        // Assert
        actual
        |> should
        |> be_equal(#(False, True, Some(False)))
        |> or_fail_with(
          "A failed run has no checked text but may already have achieved the goal",
        )
      },
    ),
    it("decline to search serialized JSON as checked text", fn() {
      // Arrange
      let sample =
        record(
          nil,
          Finished(Completed(JsonOutput(string("refund")))),
          Assessment(Unmet, [], []),
        )

      // Act
      let actual = compare_sample(sample, Unmet).text_matches

      // Assert
      actual
      |> should
      |> be_equal(Some(False))
      |> or_fail_with("A JSON string is structured output")
    }),
    it("distinguish a missing observation from a failed execution", fn() {
      // Arrange
      let expected = Expectation(ExecutionCompleted, Unmet, None)
      let cases =
        dataset(name: "missing")
        |> add_case(name: "absent", input: "missing", expect: expected)
        |> add_case(name: "available", input: "order A", expect: expected)
      let report = run_evaluation(cases, observe)
      let assert [first, CaseResult(_, _, Ok(second))] = report.cases

      // Act
      let actual = #(first.result, second.execution, second.goal_matches)

      // Assert
      actual
      |> should
      |> be_equal(#(Error(missing()), Some(ExecutionCompleted), True))
      |> or_fail_with(
        "A typed observation error should leave the other comparison intact",
      )
    }),
    it(
      "keep a negative score and its reason beside the original assessment",
      fn() {
        // Arrange
        let report =
          score_reply(scripted_model(), observe, identify_order, run_script)
        let assert [JudgedCase(name, reference, expected, Ok(result))] =
          report.cases

        // Act
        let actual = #(
          report.name,
          report.judge,
          name,
          reference,
          expected,
          result.rating,
          result.comparison.execution,
          result.comparison.assessment,
          result.comparison.evaluator,
        )

        // Assert
        actual
        |> should
        |> be_equal(#(
          "refunds",
          reviewer(),
          "declined",
          FirstOrder,
          Expectation(ExecutionCompleted, Unmet, None),
          Scored(Score(False, "No explanation")),
          Some(ExecutionCompleted),
          Assessment(Unmet, [], [EvidenceRef(nil)]),
          create_agent_ref(nil),
        ))
        |> or_fail_with(
          "A negative rating should retain its basis and the separate assessment",
        )
      },
    ),
    it("preserve an unavailable judge beside a successful execution", fn() {
      // Arrange
      let error = Unavailable("Judge unavailable", Offline)
      let report =
        score_reply(scripted_model(), observe, identify_order, fn(_, _) {
          Error(error)
        })
      let assert [JudgedCase(_, _, _, Ok(result))] = report.cases

      // Act
      let actual = #(
        result.rating,
        result.comparison.execution,
        result.comparison.goal_matches,
      )

      // Assert
      actual
      |> should
      |> be_equal(#(JudgeFailed(error), Some(ExecutionCompleted), True))
      |> or_fail_with("The judge error belongs to the rating alone")
    }),
    it(
      "retain distinct inputs for repeated names after an observation error and a failed run",
      fn() {
        // Arrange
        let expected = Expectation(ExecutionCompleted, Unmet, None)
        let report =
          dataset(name: "refunds")
          |> add_case(name: "declined", input: "missing", expect: expected)
          |> add_case(name: "declined", input: "order B", expect: expected)
          |> add_case(name: "declined", input: "order A", expect: expected)
          |> run_judged_evaluation(
            observe,
            judged_by: reviewer(),
            identify: identify_order,
            score: run_script,
          )
        let assert [
          first,
          JudgedCase(_, second, _, Ok(failed)),
          JudgedCase(_, third, _, Ok(completed)),
        ] = report.cases

        // Act
        let actual = #(
          first.input_reference,
          first.result,
          second,
          failed.comparison.execution,
          failed.comparison.assessment.overall,
          failed.rating,
          third,
          completed.rating,
        )

        // Assert
        actual
        |> should
        |> be_equal(#(
          MissingOrder,
          Error(missing()),
          SecondOrder,
          Some(ExecutionFailed),
          Achieved,
          NoOutput,
          FirstOrder,
          Scored(Score(False, "No explanation")),
        ))
        |> or_fail_with(
          "Run and observation failures must leave later scores attributable",
        )
      },
    ),
    it(
      "score later cases after a judge failure without replacing the first error",
      fn() {
        // Arrange
        let expected = Expectation(ExecutionCompleted, Unmet, None)
        let report =
          dataset(name: "refunds")
          |> add_case(name: "another case", input: "order A", expect: expected)
          |> add_case(name: "declined", input: "order A", expect: expected)
          |> run_judged_evaluation(
            observe,
            judged_by: reviewer(),
            identify: identify_order,
            score: run_script,
          )
        let assert [
          JudgedCase(_, _, _, Ok(first)),
          JudgedCase(_, _, _, Ok(second)),
        ] = report.cases

        // Act
        let actual = #(first.rating, second.rating)

        // Assert
        actual
        |> should
        |> be_equal(#(
          JudgeFailed(Invalid("Unexpected judge or input", UnexpectedRequest)),
          Scored(Score(False, "No explanation")),
        ))
        |> or_fail_with(
          "A judge error must stay local to the case that caused it",
        )
      },
    ),
    it("skip the judge for an unfinished observation", fn() {
      // Arrange
      let sample = record(nil, Ready, Assessment(NotAssessed, [], []))
      let report =
        score_reply(
          scripted_model(),
          fn(_) { Ok(sample) },
          identify_order,
          fn(_, _) { panic as "No checked output" },
        )
      let assert [JudgedCase(_, _, _, Ok(result))] = report.cases

      // Act
      let actual = #(result.comparison.execution, result.rating)

      // Assert
      actual
      |> should
      |> be_equal(#(None, NoOutput))
      |> or_fail_with("An unfinished observation should have no rating")
    }),
    it("deliver structured output intact to a judge with a typed score", fn() {
      // Arrange
      let sample =
        record(
          max,
          Finished(Completed(JsonOutput(string("approved")))),
          Assessment(Unknown, [], []),
        )
      let report =
        score_reply(
          scripted_model(),
          fn(_) { Ok(sample) },
          identify_order,
          fn(_, request) {
            let assert JsonOutput(value) = request.output
            Ok(Score(to_string(value), "Structured value"))
          },
        )
      let assert [JudgedCase(_, _, _, Ok(result))] = report.cases

      // Act
      let actual = #(
        result.comparison.run,
        result.comparison.goal_matches,
        result.rating,
      )

      // Assert
      actual
      |> should
      |> be_equal(#(
        RunId(max),
        False,
        Scored(Score("\"approved\"", "Structured value")),
      ))
      |> or_fail_with("Structured output must not be converted to a text reply")
    }),
    it("retain the judge for a dataset with no examples", fn() {
      // Arrange
      let cases = dataset(name: "empty")

      // Act
      let actual =
        run_judged_evaluation(
          cases,
          observe,
          judged_by: reviewer(),
          identify: identify_order,
          score: run_script,
        )

      // Assert
      actual
      |> should
      |> be_equal(JudgedReport("empty", reviewer(), []))
      |> or_fail_with("An empty report still identifies the named judge")
    }),
    it("leave an empty dataset empty", fn() {
      // Arrange
      let cases = dataset(name: "empty")

      // Act
      let actual = run_evaluation(cases, observe)

      // Assert
      actual
      |> should
      |> be_equal(Report("empty", []))
      |> or_fail_with("An empty dataset has no inferred outcomes")
    }),
  ])
}

fn compare_sample(
  sample: Observation(AgentRef),
  goal: GoalResult,
) -> Comparison(AgentRef) {
  let report =
    dataset(name: "comparison")
    |> add_case(
      name: "result",
      input: sample,
      expect: Expectation(ExecutionCompleted, goal, Some("refund")),
    )
    |> run_evaluation(Ok)
  let assert [CaseResult(_, _, Ok(value))] = report.cases
  value
}

fn observe(input: String) -> Result(Observation(AgentRef), Error(AgentError)) {
  case input {
    "order A" ->
      Ok(record(
        nil,
        Finished(Completed(TextOutput("No refund issued"))),
        Assessment(Unmet, [], [EvidenceRef(nil)]),
      ))
    "order B" ->
      Ok(record(
        max,
        Finished(Failed(OwnershipLost)),
        Assessment(Achieved, [], [EvidenceRef(max)]),
      ))
    _ -> Error(missing())
  }
}

fn missing() -> Error(AgentError) {
  NotFound("Run not found", AgentError(None, None, RunNotFound))
}

fn record(
  id: Uuid,
  status: RunStatus,
  assessment: Assessment,
) -> Observation(AgentRef) {
  let pin = Pin(create_agent_ref(max), DefinitionVersion("original"))
  let run =
    Run(
      RunId(id),
      RunVersion(max),
      Automatic,
      SessionId(nil),
      SharedOrder,
      pin,
      "lab",
      status,
      Some(GoalRef(max)),
      assessment,
      [],
      RunAudience(ReaderId("lab", "lee"), []),
    )
  Observation(run, create_agent_ref(id))
}

fn scripted_model() -> Model {
  Model("script", "clarity-v1", ModelOptions([]))
}

fn reviewer() -> Judge {
  Judge("clarity", scripted_model(), "Does the reply explain why?")
}

fn identify_order(input: String) -> Order {
  case input {
    "order A" -> FirstOrder
    "order B" -> SecondOrder
    _ -> MissingOrder
  }
}

fn run_script(
  selected: Judge,
  request: JudgeInput(String),
) -> Result(Score(Bool), Error(JudgeFault)) {
  let expected =
    JudgeInput(
      "refunds",
      "declined",
      "order A",
      "lab",
      RunId(nil),
      RunVersion(max),
      Pin(create_agent_ref(max), DefinitionVersion("original")),
      TextOutput("No refund issued"),
    )
  case #(selected, request) == #(reviewer(), expected) {
    True -> Ok(Score(False, "No explanation"))
    False -> Error(Invalid("Unexpected judge or input", UnexpectedRequest))
  }
}

fn live_source() -> LiveSource {
  LiveSource(
    "lab",
    RunId(nil),
    RunVersion(max),
    Pin(create_agent_ref(max), DefinitionVersion("original")),
  )
}

fn live_run() -> Run {
  record(
    nil,
    Finished(Completed(TextOutput("No refund issued"))),
    Assessment(Unmet, [], [EvidenceRef(nil)]),
  ).run
}

fn live_plan() -> LiveEvaluation(Order, Bool, JudgeFault) {
  LiveEvaluation(
    reviewer(),
    SecondOrder,
    fn(_) { True },
    authorize_live,
    score_checked,
  )
}

fn authorize_live(
  source: LiveSource,
  judge: Judge,
) -> Result(Run, Error(AgentError)) {
  case #(source, judge) == #(live_source(), reviewer()) {
    True -> Ok(live_run())
    False -> Error(missing())
  }
}

fn score_checked(
  budget: Order,
  judge: Judge,
  source: LiveSource,
  output: Output,
) -> Result(Score(Bool), Error(JudgeFault)) {
  case
    #(budget, judge, source, output)
    == #(SecondOrder, reviewer(), live_source(), TextOutput("No refund issued"))
  {
    True -> Ok(Score(False, "No explanation"))
    False -> Error(Invalid("Unexpected source or budget", UnexpectedRequest))
  }
}
