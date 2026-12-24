//// Verify independent execution, goal and optional content comparisons.

import dream_access.{type AgentRef, create_agent_ref}
import dream_agent/config.{Pin}
import dream_agent/error.{type AgentError, AgentError}
import dream_agent/evaluation.{
  type Comparison, type Observation, CaseResult, Expectation, Observation,
  Report, add_case, dataset, run_evaluation,
}
import dream_agent/execution.{ReaderId, Run, RunAudience, SharedOrder}
import dream_agent/goal.{
  type Assessment, type GoalResult, Achieved, Assessment, EvidenceRef, GoalRef,
  NotAssessed, PartiallyAchieved, RequirementRef, RequirementResult, Unknown,
  Unmet,
}
import dream_agent/identity.{DefinitionVersion, RunId, RunVersion, SessionId}
import dream_agent/outcome.{
  type RunStatus, Automatic, Completed, ExecutionCompleted, ExecutionFailed,
  Failed, Finished, JsonOutput, OwnershipLost, Ready, RunNotFound, TextOutput,
}
import dream_errors.{type Error, NotFound}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{type Uuid, max, nil}
import gleam/json.{string}
import gleam/option.{None, Some}
import snippets/evaluate_refunds.{evaluate_refunds}

pub fn tests() -> TestSuite {
  describe("Dataset comparisons", [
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
