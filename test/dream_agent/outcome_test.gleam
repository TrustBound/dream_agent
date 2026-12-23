//// Execution summaries.

import dream_agent/identity.{DecisionId, RunId}
import dream_agent/limit.{OutputTokenLimit}
import dream_agent/outcome.{
  Cancelled, Completed, ExecutionCancelled, ExecutionCompleted, ExecutionFailed,
  ExecutionOutputInvalid, ExecutionRefused, ExecutionStoppedAtLimit,
  ExecutionTrippedGuardrail, Failed, OutputInvalid, OwnershipLost, ProviderTurn,
  Refused, StoppedAtLimit, TextOutput, TrippedGuardrail, Waiting,
  WaitingForAgent, WaitingForDecision, outcome_to_summary,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{nil}
import snippets/summary.{summary}

pub fn tests() -> TestSuite {
  describe("Execution summaries", [
    it("summarize a finished response from the guide", fn() {
      // Act
      let actual = summary()

      // Assert
      actual
      |> should
      |> be_equal(ExecutionCompleted)
      |> or_fail_with(
        "Expected the operation to summarize a finished response from the guide",
      )
    }),
    it("omit private content from the completed summary", fn() {
      // Arrange
      let outcome = Completed(TextOutput("done"))

      // Act
      let actual = outcome_to_summary(outcome)

      // Assert
      actual
      |> should
      |> be_equal(ExecutionCompleted)
      |> or_fail_with(
        "Expected the operation to omit private content from the completed summary",
      )
    }),
    it("omit private content from the refused summary", fn() {
      // Arrange
      let outcome = Refused("private")

      // Act
      let actual = outcome_to_summary(outcome)

      // Assert
      actual
      |> should
      |> be_equal(ExecutionRefused)
      |> or_fail_with(
        "Expected the operation to omit private content from the refused summary",
      )
    }),
    it("omit private content from the stopped at limit summary", fn() {
      // Arrange
      let outcome = StoppedAtLimit(OutputTokenLimit)

      // Act
      let actual = outcome_to_summary(outcome)

      // Assert
      actual
      |> should
      |> be_equal(ExecutionStoppedAtLimit)
      |> or_fail_with(
        "Expected the operation to omit private content from the stopped at limit summary",
      )
    }),
    it("omit private content from the output invalid summary", fn() {
      // Arrange
      let outcome = OutputInvalid(1)

      // Act
      let actual = outcome_to_summary(outcome)

      // Assert
      actual
      |> should
      |> be_equal(ExecutionOutputInvalid)
      |> or_fail_with(
        "Expected the operation to omit private content from the output invalid summary",
      )
    }),
    it("omit private content from the tripped guardrail summary", fn() {
      // Arrange
      let outcome = TrippedGuardrail("check", "private")

      // Act
      let actual = outcome_to_summary(outcome)

      // Assert
      actual
      |> should
      |> be_equal(ExecutionTrippedGuardrail)
      |> or_fail_with(
        "Expected the operation to omit private content from the tripped guardrail summary",
      )
    }),
    it("omit private content from the cancelled summary", fn() {
      // Arrange
      let outcome = Cancelled("lee", "private")

      // Act
      let actual = outcome_to_summary(outcome)

      // Assert
      actual
      |> should
      |> be_equal(ExecutionCancelled)
      |> or_fail_with(
        "Expected the operation to omit private content from the cancelled summary",
      )
    }),
    it("omit private content from the failed summary", fn() {
      // Arrange
      let outcome = Failed(OwnershipLost)

      // Act
      let actual = outcome_to_summary(outcome)

      // Assert
      actual
      |> should
      |> be_equal(ExecutionFailed)
      |> or_fail_with(
        "Expected the operation to omit private content from the failed summary",
      )
    }),
    it("keep all waits on an execution snapshot", fn() {
      // Arrange
      let waits = [
        WaitingForDecision(DecisionId(nil)),
        WaitingForAgent(RunId(nil)),
        ProviderTurn,
      ]
      let status = Waiting(waits)

      // Act
      let actual = status

      // Assert
      actual
      |> should
      |> be_equal(
        Waiting([
          WaitingForDecision(DecisionId(nil)),
          WaitingForAgent(RunId(nil)),
          ProviderTurn,
        ]),
      )
      |> or_fail_with(
        "Expected the operation to keep all waits on an execution snapshot",
      )
    }),
  ])
}
