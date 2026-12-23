//// Shared error mapping.

import dream_access.{create_agent_ref}
import dream_agent/error.{AgentError, agent_error_to_dream_error, format_error}
import dream_agent/failure.{DuplicateField, MissingField, SchemaFault}
import dream_agent/identity.{RunId}
import dream_agent/limit.{OutputTokenLimit}
import dream_agent/outcome.{
  AnswerInvalid, AnswerRefused, BudgetNotSet, Completed, ConfigInvalid,
  ContentRemoved, DecisionChanged, DecisionClosed, DecisionDenied,
  DecisionNotFound, DefinitionUnavailable, EditDoesNotFit, ExposureUnbounded,
  InvalidStepReply, LimitReached, MessageInvalid, MigrationConflict,
  OwnershipLost, PriceNotSet, RealModelCallRefused, RecordingMismatch,
  RoleMissing, RunChanged, RunFinished, RunNotFound, SchemaOutOfDate, TextOutput,
  ToolCallStep, UnknownAgent, UnknownProvider, WrongExecution,
}
import dream_errors.{Conflict, Failed, Invalid, NotFound}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{nil}
import gleam/json.{UnexpectedEndOfInput}
import gleam/option.{Some}
import snippets/refusal.{refusal}

pub fn tests() -> TestSuite {
  describe("Shared error mapping", [
    it(
      "provide safe text and a typed failed category for a refused answer",
      fn() {
        // Act
        let actual = refusal()

        // Assert
        actual
        |> should
        |> be_equal(#("failed", "Decision answer refused"))
        |> or_fail_with(
          "Expected the operation to provide safe text and a typed failed category for a refused answer",
        )
      },
    ),
    it("preserve the config invalid cause in the invalid category", fn() {
      // Arrange
      let cause =
        AgentError(
          Some(RunId(nil)),
          Some("private-agent"),
          ConfigInvalid(DuplicateField("id")),
        )

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Invalid("Invalid schema definition", cause))
      |> or_fail_with(
        "Expected the operation to preserve the config invalid cause in the invalid category",
      )
    }),
    it("preserve the answer invalid cause in the invalid category", fn() {
      // Arrange
      let cause =
        AgentError(
          Some(RunId(nil)),
          Some("private-agent"),
          AnswerInvalid(SchemaFault([], MissingField)),
        )

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Invalid("Invalid schema input", cause))
      |> or_fail_with(
        "Expected the operation to preserve the answer invalid cause in the invalid category",
      )
    }),
    it("preserve the message invalid cause in the invalid category", fn() {
      // Arrange
      let cause =
        AgentError(
          Some(RunId(nil)),
          Some("private-agent"),
          MessageInvalid(UnexpectedEndOfInput),
        )

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Invalid("Invalid journal message", cause))
      |> or_fail_with(
        "Expected the operation to preserve the message invalid cause in the invalid category",
      )
    }),
    it("preserve the run not found cause in the not found category", fn() {
      // Arrange
      let cause =
        AgentError(Some(RunId(nil)), Some("private-agent"), RunNotFound)

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(NotFound("Run not found", cause))
      |> or_fail_with(
        "Expected the operation to preserve the run not found cause in the not found category",
      )
    }),
    it("preserve the decision not found cause in the not found category", fn() {
      // Arrange
      let cause =
        AgentError(Some(RunId(nil)), Some("private-agent"), DecisionNotFound)

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(NotFound("Decision not found", cause))
      |> or_fail_with(
        "Expected the operation to preserve the decision not found cause in the not found category",
      )
    }),
    it("preserve the run finished cause in the conflict category", fn() {
      // Arrange
      let cause =
        AgentError(
          Some(RunId(nil)),
          Some("private-agent"),
          RunFinished(Completed(TextOutput("done"))),
        )

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Conflict("Run already finished", cause))
      |> or_fail_with(
        "Expected the operation to preserve the run finished cause in the conflict category",
      )
    }),
    it("preserve the run changed cause in the conflict category", fn() {
      // Arrange
      let cause =
        AgentError(Some(RunId(nil)), Some("private-agent"), RunChanged)

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Conflict("Run state changed", cause))
      |> or_fail_with(
        "Expected the operation to preserve the run changed cause in the conflict category",
      )
    }),
    it("preserve the decision closed cause in the conflict category", fn() {
      // Arrange
      let cause =
        AgentError(
          Some(RunId(nil)),
          Some("private-agent"),
          DecisionClosed(DecisionDenied),
        )

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Conflict("Decision already closed", cause))
      |> or_fail_with(
        "Expected the operation to preserve the decision closed cause in the conflict category",
      )
    }),
    it("preserve the decision changed cause in the conflict category", fn() {
      // Arrange
      let cause =
        AgentError(Some(RunId(nil)), Some("private-agent"), DecisionChanged)

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Conflict("Decision changed", cause))
      |> or_fail_with(
        "Expected the operation to preserve the decision changed cause in the conflict category",
      )
    }),
    it("preserve the migration conflict cause in the conflict category", fn() {
      // Arrange
      let cause =
        AgentError(Some(RunId(nil)), Some("private-agent"), MigrationConflict)

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Conflict(
        "Definition migration conflicted with current state",
        cause,
      ))
      |> or_fail_with(
        "Expected the operation to preserve the migration conflict cause in the conflict category",
      )
    }),
    it("preserve the ownership lost cause in the conflict category", fn() {
      // Arrange
      let cause =
        AgentError(Some(RunId(nil)), Some("private-agent"), OwnershipLost)

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Conflict("Run ownership changed", cause))
      |> or_fail_with(
        "Expected the operation to preserve the ownership lost cause in the conflict category",
      )
    }),
    it("preserve the answer refused cause in the failed category", fn() {
      // Arrange
      let cause =
        AgentError(
          Some(RunId(nil)),
          Some("private-agent"),
          AnswerRefused(RoleMissing("private")),
        )

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Failed("Decision answer refused", cause))
      |> or_fail_with(
        "Expected the operation to preserve the answer refused cause in the failed category",
      )
    }),
    it("preserve the invalid step reply cause in the invalid category", fn() {
      // Arrange
      let cause =
        AgentError(
          Some(RunId(nil)),
          Some("private-agent"),
          InvalidStepReply(WrongExecution),
        )

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Invalid("Step reply does not match the request", cause))
      |> or_fail_with(
        "Expected the operation to preserve the invalid step reply cause in the invalid category",
      )
    }),
    it("preserve the edit does not fit cause in the invalid category", fn() {
      // Arrange
      let cause =
        AgentError(
          Some(RunId(nil)),
          Some("private-agent"),
          EditDoesNotFit(9, ToolCallStep),
        )

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Invalid("Edit does not match the recorded step", cause))
      |> or_fail_with(
        "Expected the operation to preserve the edit does not fit cause in the invalid category",
      )
    }),
    it("preserve the budget not set cause in the invalid category", fn() {
      // Arrange
      let cause =
        AgentError(Some(RunId(nil)), Some("private-agent"), BudgetNotSet)

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Invalid("Budget not set", cause))
      |> or_fail_with(
        "Expected the operation to preserve the budget not set cause in the invalid category",
      )
    }),
    it("preserve the price not set cause in the invalid category", fn() {
      // Arrange
      let cause =
        AgentError(
          Some(RunId(nil)),
          Some("private-agent"),
          PriceNotSet("a", "b"),
        )

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Invalid("Price not set", cause))
      |> or_fail_with(
        "Expected the operation to preserve the price not set cause in the invalid category",
      )
    }),
    it("preserve the unknown agent cause in the failed category", fn() {
      // Arrange
      let cause =
        AgentError(
          Some(RunId(nil)),
          Some("private-agent"),
          UnknownAgent(create_agent_ref(nil)),
        )

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Failed("Unknown agent", cause))
      |> or_fail_with(
        "Expected the operation to preserve the unknown agent cause in the failed category",
      )
    }),
    it("preserve the unknown provider cause in the failed category", fn() {
      // Arrange
      let cause =
        AgentError(
          Some(RunId(nil)),
          Some("private-agent"),
          UnknownProvider("unknown"),
        )

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Failed("Unknown provider", cause))
      |> or_fail_with(
        "Expected the operation to preserve the unknown provider cause in the failed category",
      )
    }),
    it("preserve the schema out of date cause in the failed category", fn() {
      // Arrange
      let cause =
        AgentError(
          Some(RunId(nil)),
          Some("private-agent"),
          SchemaOutOfDate(1, 2),
        )

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Failed("Storage schema is out of date", cause))
      |> or_fail_with(
        "Expected the operation to preserve the schema out of date cause in the failed category",
      )
    }),
    it("preserve the definition unavailable cause in the failed category", fn() {
      // Arrange
      let cause =
        AgentError(
          Some(RunId(nil)),
          Some("private-agent"),
          DefinitionUnavailable,
        )

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Failed("Definition unavailable", cause))
      |> or_fail_with(
        "Expected the operation to preserve the definition unavailable cause in the failed category",
      )
    }),
    it("preserve the content removed cause in the failed category", fn() {
      // Arrange
      let cause =
        AgentError(Some(RunId(nil)), Some("private-agent"), ContentRemoved)

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Failed("Content removed", cause))
      |> or_fail_with(
        "Expected the operation to preserve the content removed cause in the failed category",
      )
    }),
    it("preserve the exposure unbounded cause in the failed category", fn() {
      // Arrange
      let cause =
        AgentError(Some(RunId(nil)), Some("private-agent"), ExposureUnbounded)

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Failed("Cost exposure has no trustworthy bound", cause))
      |> or_fail_with(
        "Expected the operation to preserve the exposure unbounded cause in the failed category",
      )
    }),
    it("preserve the limit reached cause in the failed category", fn() {
      // Arrange
      let cause =
        AgentError(
          Some(RunId(nil)),
          Some("private-agent"),
          LimitReached(OutputTokenLimit),
        )

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Failed("Execution reached a limit", cause))
      |> or_fail_with(
        "Expected the operation to preserve the limit reached cause in the failed category",
      )
    }),
    it(
      "preserve the real model call refused cause in the failed category",
      fn() {
        // Arrange
        let cause =
          AgentError(
            Some(RunId(nil)),
            Some("private-agent"),
            RealModelCallRefused,
          )

        // Act
        let actual = agent_error_to_dream_error(cause)

        // Assert
        actual
        |> should
        |> be_equal(Failed("Real model call refused", cause))
        |> or_fail_with(
          "Expected the operation to preserve the real model call refused cause in the failed category",
        )
      },
    ),
    it("preserve the recording mismatch cause in the failed category", fn() {
      // Arrange
      let cause =
        AgentError(
          Some(RunId(nil)),
          Some("private-agent"),
          RecordingMismatch("private", "other"),
        )

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Failed("Recording does not match the request", cause))
      |> or_fail_with(
        "Expected the operation to preserve the recording mismatch cause in the failed category",
      )
    }),
    it("exclude diagnostic values and identifiers from display text", fn() {
      // Arrange
      let cause =
        AgentError(
          Some(RunId(nil)),
          Some("private"),
          RecordingMismatch("secret", "credential"),
        )

      // Act
      let actual = format_error(cause)

      // Assert
      actual
      |> should
      |> be_equal("Recording does not match the request")
      |> or_fail_with(
        "Expected the operation to exclude diagnostic values and identifiers from display text",
      )
    }),
  ])
}
