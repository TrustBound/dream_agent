import dream_access.{type Principal, Principal}
import dream_agent/action.{ActionRef, ActionRevision}
import dream_agent/decision.{
  type AssignmentReceipt, type Decision, type DecisionStore, type Reassignment,
  AssignmentReceipt, AssignmentWriter, Decision, DecisionStore, DecisionVersion,
  Person, Reassignment, ReviewedAction,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/identity.{type DecisionId, DecisionId}
import dream_agent/outcome.{DecisionChanged, DecisionNotFound}
import dream_errors.{type Error}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_dns, namespace_url, nil}
import gleam/option.{type Option, None, Some}
import snippets/reassignment.{transfer}
import snippets/reviewed_decision.{recipient, review}

type Lookup =
  Result(Option(Decision(String)), Error(AgentError))

type Saved =
  Result(AssignmentReceipt, Error(AgentError))

pub fn tests() -> TestSuite {
  describe("Reviewed decision snapshots", [
    it("preserve the displayed version, action and authorized details", fn() {
      // Arrange
      let view = snapshot()

      // Act
      let actual = review(view.id, store(Ok(Some(view))), caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(Some(view)))
      |> or_fail_with("Expected the displayed version and exact action")
    }),
    it("retain a person identifier independently of display names", fn() {
      // Act
      let actual = recipient("user-88")

      // Assert
      actual
      |> should
      |> be_equal(Person("user-88"))
      |> or_fail_with("Expected a typed assignment target")
    }),
    it("return no decision for an ordinary miss", fn() {
      // Act
      let actual = review(DecisionId(nil), store(Ok(None)), caller())

      // Assert
      actual
      |> should
      |> be_equal(Ok(None))
      |> or_fail_with("Expected an empty authorized lookup")
    }),
    it("keep a refusal from the scoped store", fn() {
      // Arrange
      let viewer = Principal("other", "red", [])
      let denied =
        agent_error_to_dream_error(AgentError(None, None, DecisionNotFound))

      // Act
      let actual = review(DecisionId(nil), store(Ok(Some(snapshot()))), viewer)

      // Assert
      actual
      |> should
      |> be_equal(Error(denied))
      |> or_fail_with("Expected the reader to see the authenticated caller")
    }),
    it("reject an adapter result belonging to another decision", fn() {
      // Arrange
      let wrong = Decision(..snapshot(), id: DecisionId(max))

      // Act
      let actual = review(DecisionId(nil), store(Ok(Some(wrong))), caller())

      // Assert
      actual
      |> should
      |> be_equal(changed())
      |> or_fail_with("Expected the mismatched decision to stay private")
    }),
    it("reject an adapter result from another organization", fn() {
      // Arrange
      let foreign = Decision(..snapshot(), organization: "blue")

      // Act
      let actual = review(DecisionId(nil), store(Ok(Some(foreign))), caller())

      // Assert
      actual
      |> should
      |> be_equal(changed())
      |> or_fail_with("Expected the foreign decision to stay private")
    }),
    it("return the new version after an exact transfer", fn() {
      // Arrange
      let saved = Ok(AssignmentReceipt(request(), DecisionVersion(max)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(Ok(DecisionVersion(max)))
      |> or_fail_with(
        "Expected the writer to return the new version after an exact transfer",
      )
    }),
    it("reject a foreign organization before saving", fn() {
      // Arrange
      let saved = Ok(AssignmentReceipt(request(), DecisionVersion(max)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(
          Decision(..snapshot(), organization: "other"),
          writer,
          caller(),
          recipient("user-99"),
          "on leave",
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(None, None, DecisionChanged)),
        ),
      )
      |> or_fail_with(
        "Expected the writer to reject a foreign organization before saving",
      )
    }),
    it("preserve the refusal when authority is lost", fn() {
      // Arrange
      let refusal =
        agent_error_to_dream_error(AgentError(None, None, DecisionNotFound))
      let saved = Error(refusal)
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(Error(refusal))
      |> or_fail_with(
        "Expected the writer to preserve the refusal when authority is lost",
      )
    }),
    it("reject an unchanged effective version", fn() {
      // Arrange
      let saved =
        Ok(AssignmentReceipt(request(), DecisionVersion(namespace_dns)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(None, None, DecisionChanged)),
        ),
      )
      |> or_fail_with(
        "Expected the writer to reject an unchanged effective version",
      )
    }),
    it("reject a receipt with a different organization", fn() {
      // Arrange
      let wrong = Reassignment(..request(), organization: "other")
      let saved = Ok(AssignmentReceipt(wrong, DecisionVersion(max)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(None, None, DecisionChanged)),
        ),
      )
      |> or_fail_with(
        "Expected the writer to reject a receipt with a different organization",
      )
    }),
    it("reject a receipt with a different decision", fn() {
      // Arrange
      let wrong = Reassignment(..request(), decision: DecisionId(max))
      let saved = Ok(AssignmentReceipt(wrong, DecisionVersion(max)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(None, None, DecisionChanged)),
        ),
      )
      |> or_fail_with(
        "Expected the writer to reject a receipt with a different decision",
      )
    }),
    it("reject a receipt with a different reviewed version", fn() {
      // Arrange
      let wrong = Reassignment(..request(), reviewed: DecisionVersion(nil))
      let saved = Ok(AssignmentReceipt(wrong, DecisionVersion(max)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(None, None, DecisionChanged)),
        ),
      )
      |> or_fail_with(
        "Expected the writer to reject a receipt with a different reviewed version",
      )
    }),
    it("reject a receipt with a different action revision", fn() {
      // Arrange
      let wrong =
        Reassignment(
          ..request(),
          action: Some(ReviewedAction(ActionRef(max), ActionRevision(nil))),
        )
      let saved = Ok(AssignmentReceipt(wrong, DecisionVersion(max)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(None, None, DecisionChanged)),
        ),
      )
      |> or_fail_with(
        "Expected the writer to reject a receipt with a different action revision",
      )
    }),
    it("reject a receipt with a different original assignee", fn() {
      // Arrange
      let wrong = Reassignment(..request(), previous: None)
      let saved = Ok(AssignmentReceipt(wrong, DecisionVersion(max)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(None, None, DecisionChanged)),
        ),
      )
      |> or_fail_with(
        "Expected the writer to reject a receipt with a different original assignee",
      )
    }),
    it("reject a receipt with a different actor", fn() {
      // Arrange
      let wrong = Reassignment(..request(), actor: "other")
      let saved = Ok(AssignmentReceipt(wrong, DecisionVersion(max)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(None, None, DecisionChanged)),
        ),
      )
      |> or_fail_with(
        "Expected the writer to reject a receipt with a different actor",
      )
    }),
    it("reject a receipt with a different recipient", fn() {
      // Arrange
      let wrong = Reassignment(..request(), recipient: Person("other"))
      let saved = Ok(AssignmentReceipt(wrong, DecisionVersion(max)))
      let writer = AssignmentWriter(saved, save)

      // Act
      let actual =
        transfer(snapshot(), writer, caller(), recipient("user-99"), "on leave")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(None, None, DecisionChanged)),
        ),
      )
      |> or_fail_with(
        "Expected the writer to reject a receipt with a different recipient",
      )
    }),
  ])
}

fn snapshot() -> Decision(String) {
  Decision(
    DecisionId(nil),
    DecisionVersion(namespace_dns),
    "red",
    Some(Person("user-88")),
    Some(ReviewedAction(ActionRef(max), ActionRevision(namespace_url))),
    "proposed details",
  )
}

fn changed() -> Lookup {
  Error(agent_error_to_dream_error(AgentError(None, None, DecisionChanged)))
}

fn caller() -> Principal {
  Principal("user-88", "red", ["reviewer"])
}

fn store(result: Lookup) -> DecisionStore(Lookup, String) {
  DecisionStore(result, read)
}

fn read(result: Lookup, id: DecisionId, person: Principal) -> Lookup {
  case #(id, person) == #(DecisionId(nil), caller()) {
    True -> result
    False ->
      Error(
        agent_error_to_dream_error(AgentError(None, None, DecisionNotFound)),
      )
  }
}

fn request() -> Reassignment {
  Reassignment(
    "red",
    DecisionId(nil),
    DecisionVersion(namespace_dns),
    Some(ReviewedAction(ActionRef(max), ActionRevision(namespace_url))),
    Some(Person("user-88")),
    "user-88",
    Person("user-99"),
  )
}

fn save(
  result: Saved,
  actor: Principal,
  proposed: Reassignment,
  reason: String,
) -> Saved {
  case #(actor, proposed, reason) == #(caller(), request(), "on leave") {
    True -> result
    False ->
      Error(
        agent_error_to_dream_error(AgentError(None, None, DecisionNotFound)),
      )
  }
}
