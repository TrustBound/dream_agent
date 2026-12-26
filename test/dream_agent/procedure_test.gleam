import dream_access.{
  Action, Actor, AllRows, Allow, Deny, ForPerson, Principal, SharedAccess, allow,
  anyone, authorize_action, permission, rules,
}
import dream_agent/access.{
  MemoryRef, ProcedureRef, ProcedureVersion, PublishProcedure, WriteMemory,
}
import dream_agent/authorization.{AccessDenied, Applied, Current}
import dream_agent/error.{AgentError, agent_error_to_dream_error}
import dream_agent/history.{Original, Source, Sourced}
import dream_agent/identity.{DecisionId, RunId, SessionId}
import dream_agent/memory.{Search}
import dream_agent/outcome.{HistoryDenied}
import dream_agent/procedure.{
  type Version, Policy, Publisher, Resolution, Version,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_oid, nil}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/option.{None, Some}
import snippets/local_store.{close, collection, notes as open_notes}
import snippets/publish_version.{publish_version}
import snippets/typed_memory.{notes, record}

pub fn tests() -> TestSuite {
  describe("Procedure publication", [
    it("store an ordinary note without publishing a revised procedure", fn() {
      // Arrange
      let actor = person()
      let readers = SharedAccess(AllRows(actor), [])
      let data = collection(matches, visible)
      let store = open_notes(data, readers, tools)
      let source =
        Original(Source("red", SessionId(nil), RunId(max), 1, namespace_oid))
      let decisions = new_subject()
      let publisher =
        Publisher(resolve, fn(decision) {
          send(decisions, decision)
          Ok(Nil)
        })
      let id = DecisionId(nil)
      let second = target("second")
      let assert Allow =
        authorize_action(
          policy(),
          actor,
          Action(WriteMemory(MemoryRef(nil)), "red", None),
        )
      // Act
      let assert Ok(Nil) = record(notes(store), "private", source)
      let result = publish_version(second, id, publisher)
      let decision = receive_forever(decisions)
      let saved = store.find(Search("all"), readers)
      close(data)
      // Assert
      let reason = "Add an allow rule for this authority and operation."
      #(
        saved,
        result,
        decision.id,
        decision.policy,
        decision.audit.actor,
        decision.audit.action.operation,
        decision.audit.verdict,
      )
      |> should
      |> be_equal(#(
        Ok([Sourced(source, "private")]),
        Ok(AccessDenied(reason)),
        id,
        Some(Policy("rules", "second")),
        actor,
        operation("second"),
        Deny(reason),
      ))
      |> or_fail_with(
        "Expected an ordinary note and a denied publication of the exact edit",
      )
    }),
    it("publish only after persisting the policy verdict", fn() {
      // Arrange
      let id = DecisionId(max)
      let first = target("first")
      let failure =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          HistoryDenied("audit unavailable"),
        ))
      let receipt = new_subject()
      let publisher =
        Publisher(resolve, fn(decision) {
          send(receipt, decision)
          Ok(Nil)
        })
      let failed = Publisher(resolve, fn(_) { Error(failure) })
      // Act
      let success = publish_version(first, id, publisher)
      let stored = receive_forever(receipt)
      let error = publish_version(first, DecisionId(nil), failed)
      // Assert
      #(success, stored.id, stored.audit.verdict, stored.policy, error)
      |> should
      |> be_equal(#(
        Ok(Applied(id)),
        id,
        Allow,
        Some(Policy("rules", "first")),
        Error(failure),
      ))
      |> or_fail_with(
        "Expected a committed verdict before reporting publication",
      )
    }),
  ])
}

fn matches(_, _) {
  True
}

fn visible(_, _) {
  True
}

fn tools() {
  []
}

fn target(version) {
  Version(ProcedureRef(nil), ProcedureVersion(version))
}

fn operation(version) {
  PublishProcedure(ProcedureRef(nil), ProcedureVersion(version))
}

fn person() {
  Actor(ForPerson(Principal("lee", "red", [])), [])
}

fn policy() {
  rules()
  |> allow(anyone(), to: permission(WriteMemory(MemoryRef(nil))))
  |> allow(anyone(), to: permission(operation("first")))
}

fn resolve(target: Version) {
  let ProcedureVersion(version) = target.version
  Ok(Resolution(
    Current(person(), "red", None, policy()),
    Some(Policy("rules", version)),
  ))
}
