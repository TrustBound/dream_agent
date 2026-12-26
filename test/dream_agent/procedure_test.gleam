import dream_access.{
  Action, Actor, AllRows, Allow, Deny, ForPerson, Principal, SharedAccess, allow,
  anyone, authorize_action, permission, rules,
}
import dream_agent/access.{
  MemoryRef, ProcedureRef, ProcedureVersion, PublishProcedure, WriteMemory,
}
import dream_agent/authorization.{AccessDenied, Applied, Current}
import dream_agent/error.{AgentError, agent_error_to_dream_error}
import dream_agent/history.{Original, Source, Sourced, Untraceable}
import dream_agent/identity.{DecisionId, RunId, SessionId}
import dream_agent/memory.{Search}
import dream_agent/outcome.{HistoryDenied}
import dream_agent/procedure.{
  type Version, Library, Policy, Publisher, Resolution, Version,
}
import dream_agent/provider.{CurrentInstructions}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_oid, nil}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/option.{None, Some}
import snippets/local_store.{close, collection, notes as open_notes}
import snippets/publish_version.{publish_version}
import snippets/read_procedure.{read_procedure}
import snippets/typed_memory.{notes, record}

pub fn tests() -> TestSuite {
  describe("Procedure publication", [
    it("load the authorized version and preserve the exact origin", fn() {
      // Arrange
      let first = target("first")
      let decision = publication(first)
      let readers = SharedAccess(AllRows(person()), [])
      let origin = Original(Source("red", SessionId(nil), RunId(max), 1, nil))
      let library =
        Library(fn(_, _) { Ok(Some(decision)) }, fn(version, id, audience) {
          read_body(version, id, audience, origin)
        })
      // Act
      let actual = read_procedure(first, readers, library)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Some(Sourced(origin, CurrentInstructions("step")))))
      |> or_fail_with("Keep the source attached to the authorized instructions")
    }),
    it(
      "do not read an edit using the earlier receipt or a denied decision",
      fn() {
        // Arrange
        let readers = SharedAccess(AllRows(person()), [])
        let first = publication(target("first"))
        let second = target("second")
        let denial = publication(second)
        let stale = Library(fn(_, _) { Ok(Some(first)) }, fn(_, _, _) { panic })
        let denied =
          Library(fn(_, _) { Ok(Some(denial)) }, fn(_, _, _) { panic })
        let withdrawn = Library(fn(_, _) { Ok(None) }, fn(_, _, _) { panic })
        // Act
        let actual = #(
          read_procedure(second, readers, stale),
          read_procedure(second, readers, denied),
          read_procedure(target("first"), readers, withdrawn),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(Ok(None), Ok(None), Ok(None)))
        |> or_fail_with(
          "A publication authorizes only the reviewed version under current policy",
        )
      },
    ),
    it("withhold removed and untraceable instructions", fn() {
      // Arrange
      let readers = SharedAccess(AllRows(person()), [])
      let first = target("first")
      let decision = publication(first)
      let removed =
        Library(fn(_, _) { Ok(Some(decision)) }, fn(_, _, _) { Ok(None) })
      let unknown =
        Library(fn(_, _) { Ok(Some(decision)) }, fn(_, _, _) {
          Ok(Some(Sourced(Untraceable, "secret")))
        })
      let failure =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          HistoryDenied("Unverified memory origin"),
        ))
      // Act
      let actual = #(
        read_procedure(first, readers, removed),
        read_procedure(first, readers, unknown),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(None), Error(failure)))
      |> or_fail_with(
        "Approval cannot restore a deleted or unverifiable source",
      )
    }),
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

fn publication(version) {
  let receipt = new_subject()
  let publisher =
    Publisher(resolve, fn(decision) {
      send(receipt, decision)
      Ok(Nil)
    })
  let assert Ok(_) = publish_version(version, DecisionId(max), publisher)
  receive_forever(receipt)
}

fn read_body(version, id, audience, origin) {
  let assert #(True, True, True) = #(
    version == target("first"),
    id == DecisionId(max),
    audience == SharedAccess(AllRows(person()), []),
  )
  Ok(Some(Sourced(origin, "step")))
}
