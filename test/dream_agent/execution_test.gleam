//// Exercise the single public entry point for plain and edited forks.

import dream_access.{type Principal, Principal}
import dream_agent/error.{type AgentError, AgentError}
import dream_agent/execution.{
  type ForkPoint, type ForkStore, type ForkWrite, type StepEdit,
  AssistantTextEdit, FinishedStep, ForkStore, ForkWrite, StageOutputEdit,
  StartedStep, ToolResultEdit, UserMessageEdit, create_fork, fork_request,
  set_step_edit,
}
import dream_agent/identity.{type SessionId, SessionId}
import dream_agent/message.{ResultText, UserText}
import dream_agent/outcome.{
  ContentRemoved, DecisionStep, EditDoesNotFit, ModelCallStep, RunNotFound,
  TextOutput, ToolCallStep, UserMessageStep, WorkflowStep,
}
import dream_errors.{type Error, Failed, Invalid, NotFound}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{nil, v5}
import gleam/option.{type Option, None, Some}
import snippets/correct_observation.{correct_observation}

type Journal {
  Journal(point: ForkPoint, expected: Option(StepEdit))
}

pub fn tests() -> TestSuite {
  describe("Fork session history", [
    it(
      "send only corrected tool parts with the exact editor and source cut",
      fn() {
        // Arrange
        let journal =
          store(
            FinishedStep(ToolCallStep),
            Some(ToolResultEdit([ResultText("Delivered")])),
          )

        // Act
        let actual =
          correct_observation(original(), 12, "Delivered", journal, editor())

        // Assert
        actual
        |> should
        |> be_equal(Ok(branch()))
        |> or_fail_with(
          "Expected the operation to send only corrected tool parts with the exact editor and source cut",
        )
      },
    ),
    it("replace a user message on the new branch", fn() {
      // Arrange
      let edit = UserMessageEdit([UserText("new")])
      let request = fork_request(session: original(), at: 12)
      let journal = store(FinishedStep(UserMessageStep), Some(edit))

      // Act
      let actual =
        request |> set_step_edit(edit) |> create_fork(journal, by: editor())

      // Assert
      actual
      |> should
      |> be_equal(Ok(branch()))
      |> or_fail_with(
        "Expected the operation to replace a user message on the new branch",
      )
    }),
    it("replace an assistant reply without copying private reasoning", fn() {
      // Arrange
      let edit = AssistantTextEdit("corrected")
      let request = fork_request(session: original(), at: 12)
      let journal = store(FinishedStep(ModelCallStep), Some(edit))

      // Act
      let actual =
        request |> set_step_edit(edit) |> create_fork(journal, by: editor())

      // Assert
      actual
      |> should
      |> be_equal(Ok(branch()))
      |> or_fail_with(
        "Expected the operation to replace an assistant reply without copying private reasoning",
      )
    }),
    it("supply a replacement workflow output", fn() {
      // Arrange
      let edit = StageOutputEdit(TextOutput("ready"))
      let request = fork_request(session: original(), at: 12)
      let journal = store(FinishedStep(WorkflowStep), Some(edit))

      // Act
      let actual =
        request |> set_step_edit(edit) |> create_fork(journal, by: editor())

      // Assert
      actual
      |> should
      |> be_equal(Ok(branch()))
      |> or_fail_with(
        "Expected the operation to supply a replacement workflow output",
      )
    }),
    it("retain an unfinished start on a plain fork", fn() {
      // Arrange
      let journal = store(StartedStep(ModelCallStep), None)

      // Act
      let actual =
        fork_request(session: original(), at: 12)
        |> create_fork(journal, by: editor())

      // Assert
      actual
      |> should
      |> be_equal(Ok(branch()))
      |> or_fail_with(
        "Expected the operation to retain an unfinished start on a plain fork",
      )
    }),
    it("reject a tool correction on a user message", fn() {
      // Arrange
      let journal = store(FinishedStep(UserMessageStep), None)

      // Act
      let actual =
        correct_observation(original(), 12, "Delivered", journal, editor())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Edit does not match the recorded step",
          AgentError(None, None, EditDoesNotFit(12, UserMessageStep)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject a tool correction on a user message",
      )
    }),
    it("decline to rewrite a decision", fn() {
      // Arrange
      let journal = store(FinishedStep(DecisionStep), None)

      // Act
      let actual =
        correct_observation(original(), 12, "Delivered", journal, editor())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Edit does not match the recorded step",
          AgentError(None, None, EditDoesNotFit(12, DecisionStep)),
        )),
      )
      |> or_fail_with("Expected the operation to decline to rewrite a decision")
    }),
    it("reject an edit against an unfinished observation", fn() {
      // Arrange
      let journal = store(StartedStep(ToolCallStep), None)

      // Act
      let actual =
        correct_observation(original(), 12, "Delivered", journal, editor())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Edit does not match the recorded step",
          AgentError(None, None, EditDoesNotFit(12, ToolCallStep)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject an edit against an unfinished observation",
      )
    }),
    it("propagate a source read failure", fn() {
      // Arrange
      let journal = store(FinishedStep(ToolCallStep), None)
      let other = Principal("sam", "other", [])

      // Act
      let actual =
        correct_observation(original(), 12, "Delivered", journal, other)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(NotFound("Step unavailable", AgentError(None, None, RunNotFound))),
      )
      |> or_fail_with(
        "Expected the operation to propagate a source read failure",
      )
    }),
    it("propagate a failed branch write without returning a new ID", fn() {
      // Arrange
      let journal = store(FinishedStep(ToolCallStep), None)

      // Act
      let actual =
        correct_observation(original(), 12, "Delivered", journal, editor())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed("Write refused", AgentError(None, None, ContentRemoved))),
      )
      |> or_fail_with(
        "Expected the operation to propagate a failed branch write without returning a new ID",
      )
    }),
  ])
}

fn original() -> SessionId {
  SessionId(v5(nil, "original"))
}

fn branch() -> SessionId {
  SessionId(v5(nil, "branch"))
}

fn editor() -> Principal {
  Principal("sam", "studio", ["engineer"])
}

fn store(point: ForkPoint, edit: Option(StepEdit)) -> ForkStore(Journal) {
  ForkStore(Journal(point, edit), read_step, save_branch)
}

fn read_step(
  journal: Journal,
  session: SessionId,
  sequence: Int,
  by: Principal,
) -> Result(ForkPoint, Error(AgentError)) {
  case #(session, sequence, by) == #(original(), 12, editor()) {
    True -> Ok(journal.point)
    False ->
      Error(NotFound("Step unavailable", AgentError(None, None, RunNotFound)))
  }
}

fn save_branch(
  journal: Journal,
  change: ForkWrite,
) -> Result(SessionId, Error(AgentError)) {
  case change == ForkWrite(original(), 12, editor(), journal.expected) {
    True -> Ok(branch())
    False ->
      Error(Failed("Write refused", AgentError(None, None, ContentRemoved)))
  }
}
