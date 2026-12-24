import dream_access.{type Principal, Principal}
import dream_agent/action.{ActionRef, ActionRevision}
import dream_agent/decision.{
  type Decision, type DecisionStore, Decision, DecisionStore, DecisionVersion,
  Person, ReviewedAction,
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
import snippets/reviewed_decision.{recipient, review}

type Lookup =
  Result(Option(Decision(String)), Error(AgentError))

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
