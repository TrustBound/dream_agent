//// Public recovery contract. No executable handler or provider is needed.

import dream_access.{create_agent_ref}
import dream_agent/action.{
  ActionRef, ActionRevision, AttemptId, Inconclusive, Observed, Unsupported,
}
import dream_agent/goal.{EvidenceRef}
import dream_agent/identity.{DecisionId, DefinitionVersion, RunId}
import dream_agent/replay.{
  type Binding, type Effect, AccessDenied, AgentDefinition, AnswerReady,
  Authorized, Available, CheckStatus, Checked, Confirmed, ContentUnavailable,
  Effect, EvidenceMismatch, Finished, KeepClosed, MissingDefinition,
  PendingChild, PendingDecision, PendingModel, PollTask, ReceiptWithoutContent,
  ReconcileAnswer, ReconcileChild, ReconcileModel, RemoteTask, Removed,
  RequireDefinition, RestoreDecision, RunClosed, Unchecked, Unresolved,
  UseReceipt, UseRecorded, Withhold, WorkflowInvocation, build_replay,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_url, nil}
import snippets/recover_effect.{recover_effect}

pub fn tests() -> TestSuite {
  describe("Rebuild a step", [
    it("reuse the available result under its original version", fn() {
      // Arrange
      let key = agent_binding()

      // Act
      let actual =
        build_replay(
          Finished(Available("private result")),
          pinned: key,
          under: Authorized(key),
        )

      // Assert
      actual
      |> should
      |> be_equal(UseRecorded("private result"))
      |> or_fail_with(
        "Expected the operation to reuse the available result under its original version",
      )
    }),
    it("withhold a recorded result after access is revoked", fn() {
      // Arrange
      let key = agent_binding()

      // Act
      let actual =
        build_replay(
          Finished(Available("private result")),
          pinned: key,
          under: AccessDenied,
        )

      // Assert
      actual
      |> should
      |> be_equal(Withhold)
      |> or_fail_with(
        "Expected the operation to withhold a recorded result after access is revoked",
      )
    }),
    it("require a definition when the original is missing", fn() {
      // Arrange
      let key = agent_binding()

      // Act
      let actual =
        build_replay(
          Finished(Available("private result")),
          pinned: key,
          under: MissingDefinition,
        )

      // Assert
      actual
      |> should
      |> be_equal(RequireDefinition)
      |> or_fail_with(
        "Expected the operation to require a definition when the original is missing",
      )
    }),
    it("reject a different version of the same agent", fn() {
      // Arrange
      let key = agent_binding()

      // Act
      let actual =
        build_replay(
          Finished(Available("private result")),
          pinned: key,
          under: Authorized(AgentDefinition(
            create_agent_ref(nil),
            DefinitionVersion("v2"),
          )),
        )

      // Assert
      actual
      |> should
      |> be_equal(RequireDefinition)
      |> or_fail_with(
        "Expected the operation to reject a different version of the same agent",
      )
    }),
    it("reject another agent with the same version", fn() {
      // Arrange
      let key = agent_binding()

      // Act
      let actual =
        build_replay(
          Finished(Available("private result")),
          pinned: key,
          under: Authorized(AgentDefinition(
            create_agent_ref(max),
            DefinitionVersion("v1"),
          )),
        )

      // Assert
      actual
      |> should
      |> be_equal(RequireDefinition)
      |> or_fail_with(
        "Expected the operation to reject another agent with the same version",
      )
    }),
    it("verify the exact workflow invocation before reusing a result", fn() {
      // Arrange
      let key = workflow_binding("invoice-1")

      // Act
      let actual =
        build_replay(
          Finished(Available("private result")),
          pinned: key,
          under: Authorized(workflow_binding("invoice-2")),
        )

      // Assert
      actual
      |> should
      |> be_equal(RequireDefinition)
      |> or_fail_with(
        "Expected the operation to verify the exact workflow invocation before reusing a result",
      )
    }),
    it("keep removed content distinct from a pending operation", fn() {
      // Arrange
      let key = agent_binding()

      // Act
      let actual =
        build_replay(Finished(Removed), pinned: key, under: Authorized(key))

      // Assert
      actual
      |> should
      |> be_equal(ContentUnavailable)
      |> or_fail_with(
        "Expected the operation to keep removed content distinct from a pending operation",
      )
    }),
    it("retain outstanding model attempts in dispatch order", fn() {
      // Arrange
      let key = agent_binding()
      let attempts = [AttemptId(max), AttemptId(nil)]

      // Act
      let actual =
        build_replay(
          PendingModel(attempts),
          pinned: key,
          under: Authorized(key),
        )

      // Assert
      actual
      |> should
      |> be_equal(ReconcileModel(attempts))
      |> or_fail_with(
        "Expected the operation to retain outstanding model attempts in dispatch order",
      )
    }),
    it("reconcile a model start with no dispatch evidence", fn() {
      // Arrange
      let key = agent_binding()

      // Act
      let actual =
        build_replay(PendingModel([]), pinned: key, under: Authorized(key))

      // Assert
      actual
      |> should
      |> be_equal(ReconcileModel([]))
      |> or_fail_with(
        "Expected the operation to reconcile a model start with no dispatch evidence",
      )
    }),
    it("restore the same pending review", fn() {
      // Arrange
      let key = agent_binding()
      let id = DecisionId(max)

      // Act
      let actual =
        build_replay(PendingDecision(id), pinned: key, under: Authorized(key))

      // Assert
      actual
      |> should
      |> be_equal(RestoreDecision(id))
      |> or_fail_with(
        "Expected the operation to restore the same pending review",
      )
    }),
    it("route a committed answer to its original decision", fn() {
      // Arrange
      let key = agent_binding()
      let id = DecisionId(nil)

      // Act
      let actual =
        build_replay(AnswerReady(id), pinned: key, under: Authorized(key))

      // Assert
      actual
      |> should
      |> be_equal(ReconcileAnswer(id))
      |> or_fail_with(
        "Expected the operation to route a committed answer to its original decision",
      )
    }),
    it("reconcile a started child by run identity", fn() {
      // Arrange
      let key = agent_binding()
      let id = RunId(nil)

      // Act
      let actual =
        build_replay(PendingChild(id), pinned: key, under: Authorized(key))

      // Assert
      actual
      |> should
      |> be_equal(ReconcileChild(id))
      |> or_fail_with(
        "Expected the operation to reconcile a started child by run identity",
      )
    }),
    it("request read only status using the stable action identity", fn() {
      // Arrange
      let key = agent_binding()
      let intent = refund()

      // Act
      let actual =
        recover_effect(intent, Unchecked, pinned: key, under: Authorized(key))

      // Assert
      actual
      |> should
      |> be_equal(CheckStatus(intent))
      |> or_fail_with(
        "Expected the operation to request read only status using the stable action identity",
      )
    }),
    it("preserve an unsupported status lookup", fn() {
      // Arrange
      let key = agent_binding()
      let intent = refund()

      // Act
      let actual =
        recover_effect(
          intent,
          Checked(Unsupported),
          pinned: key,
          under: Authorized(key),
        )

      // Assert
      actual
      |> should
      |> be_equal(Unresolved(intent, Unsupported))
      |> or_fail_with(
        "Expected the operation to preserve an unsupported status lookup",
      )
    }),
    it(
      "preserve inconclusive evidence separately from unsupported lookup",
      fn() {
        // Arrange
        let key = agent_binding()
        let intent = refund()
        let receipt = EvidenceRef(namespace_url)

        // Act
        let actual =
          recover_effect(
            intent,
            Checked(Inconclusive([receipt])),
            pinned: key,
            under: Authorized(key),
          )

        // Assert
        actual
        |> should
        |> be_equal(Unresolved(intent, Inconclusive([receipt])))
        |> or_fail_with(
          "Expected the operation to preserve inconclusive evidence separately from unsupported lookup",
        )
      },
    ),
    it("leave an empty observation unresolved", fn() {
      // Arrange
      let key = agent_binding()
      let intent = refund()

      // Act
      let actual =
        recover_effect(
          intent,
          Checked(Observed([])),
          pinned: key,
          under: Authorized(key),
        )

      // Assert
      actual
      |> should
      |> be_equal(Unresolved(intent, Observed([])))
      |> or_fail_with(
        "Expected the operation to leave an empty observation unresolved",
      )
    }),
    it("avoid equating an observation with confirmation", fn() {
      // Arrange
      let key = agent_binding()
      let intent = refund()
      let receipt = EvidenceRef(namespace_url)

      // Act
      let actual =
        recover_effect(
          intent,
          Checked(Observed([receipt])),
          pinned: key,
          under: Authorized(key),
        )

      // Assert
      actual
      |> should
      |> be_equal(Unresolved(intent, Observed([receipt])))
      |> or_fail_with(
        "Expected the operation to avoid equating an observation with confirmation",
      )
    }),
    it("recover a confirmed refund with no repeat write", fn() {
      // Arrange
      let key = agent_binding()
      let intent = refund()
      let receipt = EvidenceRef(namespace_url)

      // Act
      let actual =
        recover_effect(
          intent,
          Confirmed(intent, receipt, Available("refunded")),
          pinned: key,
          under: Authorized(key),
        )

      // Assert
      actual
      |> should
      |> be_equal(UseReceipt(intent, receipt, "refunded"))
      |> or_fail_with(
        "Expected the operation to recover a confirmed refund with no repeat write",
      )
    }),
    it("retain a confirmed effect after removal of its body", fn() {
      // Arrange
      let key = agent_binding()
      let intent = refund()
      let receipt = EvidenceRef(namespace_url)

      // Act
      let actual =
        recover_effect(
          intent,
          Confirmed(intent, receipt, Removed),
          pinned: key,
          under: Authorized(key),
        )

      // Assert
      actual
      |> should
      |> be_equal(ReceiptWithoutContent(intent, receipt))
      |> or_fail_with(
        "Expected the operation to retain a confirmed effect after removal of its body",
      )
    }),
    it("reject a receipt from a different intentional refund", fn() {
      // Arrange
      let key = agent_binding()
      let intent = refund()
      let receipt = EvidenceRef(namespace_url)
      let other = Effect(ActionRef(namespace_url), ActionRevision(max))

      // Act
      let actual =
        recover_effect(
          intent,
          Confirmed(other, receipt, Available("refunded")),
          pinned: key,
          under: Authorized(key),
        )

      // Assert
      actual
      |> should
      |> be_equal(EvidenceMismatch)
      |> or_fail_with(
        "Expected the operation to reject a receipt from a different intentional refund",
      )
    }),
    it("reject a receipt for the previous action revision", fn() {
      // Arrange
      let key = agent_binding()
      let intent = refund()
      let receipt = EvidenceRef(namespace_url)
      let other = Effect(ActionRef(nil), ActionRevision(namespace_url))

      // Act
      let actual =
        recover_effect(
          intent,
          Confirmed(other, receipt, Removed),
          pinned: key,
          under: Authorized(key),
        )

      // Assert
      actual
      |> should
      |> be_equal(EvidenceMismatch)
      |> or_fail_with(
        "Expected the operation to reject a receipt for the previous action revision",
      )
    }),
    it("keep the run closed after late confirmation", fn() {
      // Arrange
      let key = agent_binding()
      let intent = refund()
      let receipt = EvidenceRef(namespace_url)

      // Act
      let actual =
        recover_effect(
          intent,
          Confirmed(intent, receipt, Available("refunded")),
          pinned: key,
          under: RunClosed,
        )

      // Assert
      actual
      |> should
      |> be_equal(KeepClosed)
      |> or_fail_with(
        "Expected the operation to keep the run closed after late confirmation",
      )
    }),
    it("withhold the receipt when authority has changed", fn() {
      // Arrange
      let key = agent_binding()
      let intent = refund()
      let receipt = EvidenceRef(namespace_url)

      // Act
      let actual =
        recover_effect(
          intent,
          Confirmed(intent, receipt, Available("private")),
          pinned: key,
          under: AccessDenied,
        )

      // Assert
      actual
      |> should
      |> be_equal(Withhold)
      |> or_fail_with(
        "Expected the operation to withhold the receipt when authority has changed",
      )
    }),
    it("poll the existing remote task of a pinned workflow", fn() {
      // Arrange
      let key = workflow_binding("invoice-1")
      let intent = refund()

      // Act
      let actual =
        recover_effect(
          intent,
          RemoteTask("task-id"),
          pinned: key,
          under: Authorized(key),
        )

      // Assert
      actual
      |> should
      |> be_equal(PollTask(intent, "task-id"))
      |> or_fail_with(
        "Expected the operation to poll the existing remote task of a pinned workflow",
      )
    }),
  ])
}

fn agent_binding() -> Binding {
  AgentDefinition(create_agent_ref(nil), DefinitionVersion("v1"))
}

fn workflow_binding(key: String) -> Binding {
  WorkflowInvocation(create_agent_ref(nil), DefinitionVersion("v1"), key)
}

fn refund() -> Effect {
  Effect(ActionRef(nil), ActionRevision(max))
}
