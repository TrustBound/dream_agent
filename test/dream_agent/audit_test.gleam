import dream_access.{
  type Principal, Action, Actor, Allow, AuditRecord as AccessRecord, ForPerson,
  MatchedRule, Principal, allow, authorize_with_audit, permission, role, rules,
}
import dream_agent/access.{
  type Operation, AnswerDecision, ApproveAction, CallTool, Dispatch,
  create_tool_ref,
}
import dream_agent/action.{ActionRef, ActionRevision}
import dream_agent/audit.{
  type AuditRecord, type RuleCheck, AuditRecord, AuditStore, Closed, Opened,
  Refused, RuleCheck,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/identity.{type DecisionId, DecisionId, RunId}
import dream_agent/outcome.{DecisionApproved, HistoryDenied}
import dream_agent/replay.{Available, Effect, Removed}
import dream_errors.{type Error}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_dns, namespace_oid, namespace_url, nil}
import gleam/option.{None, Some}
import gleam/time/timestamp.{from_unix_seconds}
import snippets/decision_history.{inspect_decision}

type Records =
  List(AuditRecord(String))

pub fn tests() -> TestSuite {
  describe("Decision audit reads", [
    it(
      "preserve the checked action, grant path and decisive rule after removal",
      fn() {
        // Arrange
        let approval =
          ApproveAction(ActionRef(namespace_url), ActionRevision(max))
        let operation = Action(approval, "red", None)
        let actor = Actor(ForPerson(reviewer()), [])
        let proof =
          AccessRecord(
            actor,
            operation,
            Allow,
            MatchedRule(0, role("reviewer"), []),
          )
        let expected =
          AuditRecord(
            ..closed(),
            checks: [RuleCheck(namespace_oid, proof)],
            detail: Some(Removed),
          )
        let removed = AuditRecord(..closed(), detail: Some(Removed))

        // Act
        let actual = history([opened(), removed], reader())

        // Assert
        actual
        |> should
        |> be_equal(Ok([opened(), expected]))
        |> or_fail_with(
          "Expected the original evaluation after deleting the optional body",
        )
      },
    ),
    it("keep authorized content and the supplied journal order", fn() {
      // Arrange
      let records = [opened(), closed()]

      // Act
      let actual = history(records, reader())

      // Assert
      actual
      |> should
      |> be_equal(Ok(records))
      |> or_fail_with(
        "Expected the complete authorized history in the original order",
      )
    }),
    it("retain each matching check in evaluation order", fn() {
      // Arrange
      let checks = [
        check(AnswerDecision(DecisionId(nil)), "red"),
        check(
          ApproveAction(ActionRef(namespace_url), ActionRevision(max)),
          "red",
        ),
      ]
      let event = AuditRecord(..closed(), checks: checks)

      // Act
      let actual = history([event], reader())

      // Assert
      actual
      |> should
      |> be_equal(Ok([event]))
      |> or_fail_with("Expected both the decision and action checks")
    }),
    it("reject an unrelated dispatch even after a matching check", fn() {
      // Arrange
      let checks = [
        check(AnswerDecision(DecisionId(nil)), "red"),
        check(Dispatch(ActionRef(nil), ActionRevision(max)), "red"),
      ]
      let event = AuditRecord(..closed(), checks: checks)

      // Act
      let actual = history([event], reader())

      // Assert
      actual
      |> should
      |> be_equal(denied("Decision audit scope mismatch"))
      |> or_fail_with("Expected the dispatch to target the same effect")
    }),
    it("keep the refused submission distinct from the effective revision", fn() {
      // Arrange
      let submitted = Effect(ActionRef(namespace_url), ActionRevision(nil))
      let proof =
        check(ApproveAction(submitted.action, submitted.revision), "red")
      let event =
        AuditRecord(..closed(), event: Refused(Some(submitted)), checks: [proof])

      // Act
      let actual = history([opened(), event], reader())

      // Assert
      actual
      |> should
      |> be_equal(Ok([opened(), event]))
      |> or_fail_with("Expected the rule check for the submitted revision")
    }),
    it(
      "reject proof for the effective action attached to another submission",
      fn() {
        // Arrange
        let submitted = Effect(ActionRef(namespace_url), ActionRevision(nil))
        let event = AuditRecord(..closed(), event: Refused(Some(submitted)))

        // Act
        let actual = history([event], reader())

        // Assert
        actual
        |> should
        |> be_equal(denied("Decision audit scope mismatch"))
        |> or_fail_with("Expected the refusal to match its own submission")
      },
    ),
    it("reject a history that combines events from different runs", fn() {
      // Arrange
      let other = AuditRecord(..closed(), run_id: RunId(namespace_dns))

      // Act
      let actual = history([opened(), other], reader())

      // Assert
      actual
      |> should
      |> be_equal(denied("Decision audit scope mismatch"))
      |> or_fail_with("Expected one run per decision")
    }),
    it("allow an empty authorized history", fn() {
      // Act
      let actual = history([], reader())

      // Assert
      actual
      |> should
      |> be_equal(Ok([]))
      |> or_fail_with("Expected the reader's authorized empty history")
    }),
    it("keep the refusal when a reviewer lacks current audit access", fn() {
      // Act
      let actual = history([closed()], reviewer())

      // Assert
      actual
      |> should
      |> be_equal(denied("Access refused"))
      |> or_fail_with(
        "Expected a review grant to confer no access to the audit",
      )
    }),
    it(
      "refuse a reader with the same identity in a different organization",
      fn() {
        // Arrange
        let foreign = Principal(..reader(), organization: "blue")

        // Act
        let actual = history([opened()], foreign)

        // Assert
        actual
        |> should
        |> be_equal(denied("Access refused"))
        |> or_fail_with(
          "Expected the reader query to reject the foreign principal",
        )
      },
    ),
    it("reject a mixed result with one foreign event", fn() {
      // Arrange
      let foreign = AuditRecord(..closed(), organization: "blue")

      // Act
      let actual = history([opened(), foreign], reader())

      // Assert
      actual
      |> should
      |> be_equal(denied("Decision audit scope mismatch"))
      |> or_fail_with("Expected no partial result for a mixed scope")
    }),
    it("reject an unrelated decision in the event envelope", fn() {
      // Arrange
      let wrong = AuditRecord(..opened(), decision_id: DecisionId(max))

      // Act
      let actual = history([wrong], reader())

      // Assert
      actual
      |> should
      |> be_equal(denied("Decision audit scope mismatch"))
      |> or_fail_with("Expected the requested decision identity")
    }),
    it("reject another decision in the recorded authorization", fn() {
      // Arrange
      let wrong = check(AnswerDecision(DecisionId(max)), "red")
      let mixed = AuditRecord(..closed(), checks: [wrong])

      // Act
      let actual = history([mixed], reader())

      // Assert
      actual
      |> should
      |> be_equal(denied("Decision audit scope mismatch"))
      |> or_fail_with("Expected the rule to describe this decision")
    }),
    it("reject a rule attached to a different action revision", fn() {
      // Arrange
      let wrong =
        check(
          ApproveAction(ActionRef(namespace_url), ActionRevision(nil)),
          "red",
        )
      let mixed = AuditRecord(..closed(), checks: [wrong])

      // Act
      let actual = history([mixed], reader())

      // Assert
      actual
      |> should
      |> be_equal(denied("Decision audit scope mismatch"))
      |> or_fail_with("Expected an exact action revision")
    }),
    it("reject an authorization record from another organization", fn() {
      // Arrange
      let wrong = check(AnswerDecision(DecisionId(nil)), "blue")
      let mixed = AuditRecord(..closed(), checks: [wrong])

      // Act
      let actual = history([mixed], reader())

      // Assert
      actual
      |> should
      |> be_equal(denied("Decision audit scope mismatch"))
      |> or_fail_with("Expected the rule to belong to the original tenant")
    }),
  ])
}

fn reader() -> Principal {
  Principal("pat", "red", ["auditor"])
}

fn reviewer() -> Principal {
  Principal("lee", "red", ["reviewer"])
}

fn check(operation: Operation, organization: String) -> RuleCheck {
  let policy = rules() |> allow(role("reviewer"), to: permission(operation))
  let record =
    authorize_with_audit(
      policy,
      Actor(ForPerson(reviewer()), []),
      Action(operation, organization, None),
    )
  RuleCheck(namespace_oid, record)
}

fn opened() -> AuditRecord(String) {
  AuditRecord(
    "red",
    DecisionId(nil),
    RunId(max),
    namespace_dns,
    1,
    from_unix_seconds(1),
    "creator",
    Opened,
    Some(Effect(ActionRef(namespace_url), ActionRevision(max))),
    [check(CallTool(create_tool_ref(namespace_dns)), "red")],
    None,
  )
}

fn closed() -> AuditRecord(String) {
  AuditRecord(
    ..opened(),
    event_id: namespace_oid,
    position: 2,
    at: from_unix_seconds(2),
    actor: "lee",
    event: Closed(DecisionApproved),
    checks: [
      check(ApproveAction(ActionRef(namespace_url), ActionRevision(max)), "red"),
    ],
    detail: Some(Available("review notes")),
  )
}

fn history(
  rows: Records,
  person: Principal,
) -> Result(Records, Error(AgentError)) {
  inspect_decision(DecisionId(nil), AuditStore(rows, read), person)
}

fn read(
  rows: Records,
  key: DecisionId,
  person: Principal,
) -> Result(Records, Error(AgentError)) {
  case #(key, person) == #(DecisionId(nil), reader()) {
    True -> Ok(rows)
    False -> denied("Access refused")
  }
}

fn denied(reason: String) -> Result(Records, Error(AgentError)) {
  Error(
    agent_error_to_dream_error(AgentError(None, None, HistoryDenied(reason))),
  )
}
