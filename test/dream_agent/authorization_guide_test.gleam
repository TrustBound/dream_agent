//// Exercise each public guide example with independent actors.

import dream_access.{
  Action, Actor, Allow, AsItself, Ask, Deny, ForPerson, Principal, ask,
  authorize_action, create_agent_ref, directly, role,
}
import dream_agent/access.{
  ApproveAction, Dispatch, MemoryRef, NoRows, ReadMemory, ReaderColumns,
  RequireAll, audience_to_predicate,
}
import dream_agent/action.{ActionRef, ActionRevision}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_dns, namespace_url, nil}
import gleam/option.{None, Some}
import snippets/delegated_review.{build_review_rules}
import snippets/own_authority.{build_index_rules}
import snippets/shared_readers.{authorize_receipt}

pub fn tests() -> TestSuite {
  describe("Authorization guide", [
    it("requires review for the operator acting through the named agent", fn() {
      // Arrange
      let agent = create_agent_ref(namespace_url)
      let action = ActionRef(nil)
      let revision = ActionRevision(max)
      let policy = build_review_rules(agent, action, revision)
      let operator =
        Actor(ForPerson(Principal("Jo", "team", ["operator"])), [agent])
      let request = Action(Dispatch(action, revision), "team", None)
      // Act
      let actual = authorize_action(policy, operator, request)
      // Assert
      actual
      |> should
      |> be_equal(Ask(ask(answered_by: directly(role("reviewer")))))
      |> or_fail_with("Require the designated direct reviewer")
    }),
    it("lets only the reviewer approve the proposed revision", fn() {
      // Arrange
      let agent = create_agent_ref(namespace_url)
      let action = ActionRef(nil)
      let revision = ActionRevision(max)
      let policy = build_review_rules(agent, action, revision)
      let reviewer =
        Actor(ForPerson(Principal("Ari", "team", ["reviewer"])), [])
      let request = Action(ApproveAction(action, revision), "team", None)
      // Act
      let actual = authorize_action(policy, reviewer, request)
      // Assert
      actual |> should |> be_equal(Allow) |> or_fail_with("Allow Ari to review")
    }),
    it("refuses approval from the recipient", fn() {
      // Arrange
      let action = ActionRef(nil)
      let revision = ActionRevision(max)
      let policy =
        build_review_rules(create_agent_ref(namespace_url), action, revision)
      let recipient =
        Actor(ForPerson(Principal("Sam", "team", ["recipient"])), [])
      let request = Action(ApproveAction(action, revision), "team", None)
      // Act
      let actual = authorize_action(policy, recipient, request)
      // Assert
      actual
      |> should
      |> be_equal(Deny("Add an allow rule for this authority and operation."))
      |> or_fail_with("Reading cannot approve a change")
    }),
    it(
      "lets the registered indexer read its collection under its own authority",
      fn() {
        // Arrange
        let indexer = create_agent_ref(namespace_url)
        let collection = MemoryRef(namespace_dns)
        let policy = build_index_rules(indexer, collection)
        let sponsor = Principal("Ari", "team", [])
        let worker = Actor(AsItself(indexer, "team", [sponsor]), [])
        // Act
        let actual =
          authorize_action(
            policy,
            worker,
            Action(ReadMemory(collection), "team", None),
          )
        // Assert
        actual
        |> should
        |> be_equal(Allow)
        |> or_fail_with("Authorize the indexer by reference")
      },
    ),
    it("withholds the indexer's permission from its sponsor", fn() {
      // Arrange
      let collection = MemoryRef(namespace_dns)
      let policy =
        build_index_rules(create_agent_ref(namespace_url), collection)
      let sponsor = Actor(ForPerson(Principal("Ari", "team", [])), [])
      // Act
      let actual =
        authorize_action(
          policy,
          sponsor,
          Action(ReadMemory(collection), "team", None),
        )
      // Assert
      actual
      |> should
      |> be_equal(Deny("Add an allow rule for this authority and operation."))
      |> or_fail_with("Require a separate grant for Ari")
    }),
    it("checks both readers with their own identities and roles", fn() {
      // Arrange
      let agent = create_agent_ref(namespace_url)
      let sender =
        Actor(ForPerson(Principal("Jo", "team", ["operator"])), [agent])
      let reader = Actor(ForPerson(Principal("Sam", "team", ["recipient"])), [])
      // Act
      let actual =
        authorize_receipt(agent, by: sender, readers: [Some(reader)])
        |> audience_to_predicate
      // Assert
      actual
      |> should
      |> be_equal(
        RequireAll(ReaderColumns("team", Some("Jo"), ["operator"], False), [
          ReaderColumns("team", Some("Sam"), ["recipient"], False),
        ]),
      )
      |> or_fail_with("Require a match for each reader in the same query")
    }),
    it("refuses the shared read when a recipient cannot be resolved", fn() {
      // Arrange
      let agent = create_agent_ref(namespace_url)
      let sender =
        Actor(ForPerson(Principal("Jo", "team", ["operator"])), [agent])
      // Act
      let actual =
        authorize_receipt(agent, by: sender, readers: [None])
        |> audience_to_predicate
      // Assert
      actual
      |> should
      |> be_equal(NoRows("Supply a current identity for every reader."))
      |> or_fail_with("Keep the missing reader in the check")
    }),
  ])
}
