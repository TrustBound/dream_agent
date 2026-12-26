//// Exercise the authorization boundaries associated with the OWASP 2026
//// agent risks. The store records actual effects independently of verdicts.

import dream_access.{
  type Actor, type AudienceAccess, type AuditRecord, type Rules, Action, Actor,
  Allow, AsItself, Ask, AuditRecord, Deny, ForPerson, InvalidScope, MatchedRule,
  Principal, Unmatched, add_approval, allow, ask, authorize_audience,
  create_agent_ref, deny, directly, itself, permission, role, rules, through,
}
import dream_agent/access.{
  type Operation, ApproveAction, AssessGoal, CallServer, CallTool, ChangeRules,
  Dispatch, Handoff, MemoryRef, ProcedureRef, ProcedureVersion, PublishMessage,
  PublishProcedure, ReadEvidence, ReadMemory, ReadRuns, ServerRef, Start,
  WriteMemory, create_tool_ref,
}
import dream_agent/action.{ActionRef, ActionRevision}
import dream_agent/authorization.{
  AccessDenied, Applied, Current, ManagedStore, ReviewRequired, run_authorized,
}
import dream_agent/config.{Pin}
import dream_agent/execution.{ReaderId, Run, RunAudience, SharedOrder}
import dream_agent/goal.{Assessment, EvidenceRef, GoalRef, NotAssessed}
import dream_agent/history.{
  Derived, Input, Original, Selection, Source, Sourced, get_messages,
}
import dream_agent/identity.{DefinitionVersion, RunId, RunVersion, SessionId}
import dream_agent/message.{UserMessage, UserText}
import dream_agent/outcome.{Automatic, Running}
import dream_agent/sharing.{load_shared_history}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_dns, namespace_oid, namespace_url, nil}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/list.{reverse}
import gleam/option.{None, Some}
import gleam/result.{map}
import gleam/set.{from_list}

type Event {
  Checked(AuditRecord(Operation))
  ReadScope(AudienceAccess)
  AppliedTo(Operation)
  End
}

pub fn tests() -> TestSuite {
  describe("Authorization boundaries for agent risks", [
    it(
      "keep application receipt access independent from supervisor assessment",
      fn() {
        // Arrange
        let person = actor()
        let agent = create_agent_ref(max)
        let supervisor =
          Actor(AsItself(agent, "team", [Principal("sponsor", "team", [])]), [])
        let read = ReadEvidence(EvidenceRef(namespace_oid))
        let write = AssessGoal(GoalRef(nil))
        let policy =
          granted(read) |> allow(itself(agent), to: permission(write))
        // Act
        let #(read_result, _) = checked(read, policy, person)
        let #(write_result, _) = checked(write, policy, supervisor)
        let actual = #(
          read_result,
          write_result,
          checked(write, policy, person),
          checked(read, policy, supervisor),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok(Applied(read)),
          Ok(Applied(write)),
          unmatched(person, write),
          unmatched(supervisor, read),
        ))
        |> or_fail_with(
          "Expected separate decisions for receipt access and supervisor assessment",
        )
      },
    ),
    it(
      "allow application assessment without granting the independent agent a write",
      fn() {
        // Arrange
        let agent = create_agent_ref(max)
        let independent =
          Actor(AsItself(agent, "team", [Principal("sponsor", "team", [])]), [])
        let read = ReadEvidence(EvidenceRef(namespace_oid))
        let write = AssessGoal(GoalRef(nil))
        let policy =
          granted(write) |> allow(itself(agent), to: permission(read))
        // Act
        let #(read_result, _) = checked(read, policy, independent)
        let #(write_result, _) = checked(write, policy, actor())
        let actual = #(
          read_result,
          write_result,
          checked(write, policy, independent),
          checked(read, policy, actor()),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok(Applied(read)),
          Ok(Applied(write)),
          unmatched(independent, write),
          unmatched(actor(), read),
        ))
        |> or_fail_with(
          "Expected the independent agent to retain receipt access alone",
        )
      },
    ),
    it(
      "ASI01 refuse a substituted goal after authorizing the original assessment",
      fn() {
        // Arrange

        let op = AssessGoal(GoalRef(max))
        let person = actor()
        let policy = granted(AssessGoal(GoalRef(nil)))
        // Act
        let actual = checked(op, policy, person)
        // Assert
        actual
        |> should
        |> be_equal(unmatched(person, op))
        |> or_fail_with(
          "Expected to ASI01 refuse a substituted goal after authorizing the original assessment",
        )
      },
    ),
    it(
      "ASI02 block a changed revision despite a grant for the previous dispatch",
      fn() {
        // Arrange

        let op = Dispatch(ActionRef(nil), ActionRevision(max))
        let person = actor()
        let policy =
          granted(Dispatch(ActionRef(nil), ActionRevision(namespace_dns)))
        // Act
        let actual = checked(op, policy, person)
        // Assert
        actual
        |> should
        |> be_equal(unmatched(person, op))
        |> or_fail_with(
          "Expected to ASI02 block a changed revision despite a grant for the previous dispatch",
        )
      },
    ),
    it(
      "ASI03 refuse a delegated call when the operator role has been withdrawn",
      fn() {
        // Arrange

        let op = CallTool(create_tool_ref(max))
        let person =
          Actor(ForPerson(Principal("jo", "team", [])), [create_agent_ref(nil)])
        let policy = granted(op)
        // Act
        let actual = checked(op, policy, person)
        // Assert
        actual
        |> should
        |> be_equal(unmatched(person, op))
        |> or_fail_with(
          "Expected to ASI03 refuse a delegated call when the operator role has been withdrawn",
        )
      },
    ),
    it(
      "ASI04 reject a substituted server even when the registered tool is allowed",
      fn() {
        // Arrange

        let op = CallServer(ServerRef(max))
        let person = actor()
        let policy =
          granted(CallTool(create_tool_ref(namespace_url)))
          |> allow(role("operator"), to: permission(CallServer(ServerRef(nil))))
        // Act
        let actual = checked(op, policy, person)
        // Assert
        actual
        |> should
        |> be_equal(unmatched(person, op))
        |> or_fail_with(
          "Expected to ASI04 reject a substituted server even when the registered tool is allowed",
        )
      },
    ),
    it(
      "ASI05 refuse a shell tool explicitly denied on the delegation path",
      fn() {
        // Arrange
        let subject = through(role("operator"), create_agent_ref(nil))
        let op = CallTool(create_tool_ref(namespace_url))
        let person = actor()
        let policy = granted(op) |> deny(subject, to: permission(op))
        // Act
        let actual = checked(op, policy, person)
        // Assert
        actual
        |> should
        |> be_equal(rejected(
          person,
          op,
          MatchedRule(0, subject, [create_agent_ref(nil)]),
          "An explicit deny rule applies.",
        ))
        |> or_fail_with(
          "Expected to ASI05 refuse a shell tool explicitly denied on the delegation path",
        )
      },
    ),
    it(
      "ASI06 prevent publishing an unreviewed procedure version from writable memory",
      fn() {
        // Arrange

        let op =
          PublishProcedure(ProcedureRef(nil), ProcedureVersion("changed"))
        let person = actor()
        let policy =
          granted(WriteMemory(MemoryRef(nil)))
          |> allow(
            role("operator"),
            to: permission(PublishProcedure(
              ProcedureRef(nil),
              ProcedureVersion("reviewed"),
            )),
          )
        // Act
        let actual = checked(op, policy, person)
        // Assert
        actual
        |> should
        |> be_equal(unmatched(person, op))
        |> or_fail_with(
          "Expected to ASI06 prevent publishing an unreviewed procedure version from writable memory",
        )
      },
    ),
    it(
      "ASI07 prevent a second agent from publishing as an authorized sender",
      fn() {
        // Arrange

        let op = PublishMessage("issue", DefinitionVersion("v1"))
        let person =
          Actor(ForPerson(Principal("jo", "team", ["operator"])), [
            create_agent_ref(nil),
            create_agent_ref(max),
          ])
        let policy = granted(op)
        // Act
        let actual = checked(op, policy, person)
        // Assert
        actual
        |> should
        |> be_equal(rejected(
          person,
          op,
          Unmatched(person.through),
          "Add an allow rule with through for this agent and operation.",
        ))
        |> or_fail_with(
          "Expected to ASI07 prevent a second agent from publishing as an authorized sender",
        )
      },
    ),
    it("ASI08 prevent a handoff to an unapproved downstream definition", fn() {
      // Arrange
      let target = create_agent_ref(namespace_oid)
      let op = Handoff(RunId(nil), Pin(target, DefinitionVersion("other")))
      let person = actor()
      let policy =
        granted(Handoff(RunId(nil), Pin(target, DefinitionVersion("pinned"))))
      // Act
      let actual = checked(op, policy, person)
      // Assert
      actual
      |> should
      |> be_equal(unmatched(person, op))
      |> or_fail_with(
        "Expected to ASI08 prevent a handoff to an unapproved downstream definition",
      )
    }),
    it("ASI09 refuse approval by a receipt reader posing as the reviewer", fn() {
      // Arrange

      let op = ApproveAction(ActionRef(max), ActionRevision(nil))
      let person = Actor(ForPerson(Principal("sam", "team", ["recipient"])), [])
      let policy =
        rules()
        |> allow(
          role("recipient"),
          to: permission(ReadRuns(create_agent_ref(nil))),
        )
        |> allow(directly(role("reviewer")), to: permission(op))
      // Act
      let actual = checked(op, policy, person)
      // Assert
      actual
      |> should
      |> be_equal(unmatched(person, op))
      |> or_fail_with(
        "Expected to ASI09 refuse approval by a receipt reader posing as the reviewer",
      )
    }),
    it(
      "ASI10 prevent a self-acting agent from using sponsor rights to change rules",
      fn() {
        // Arrange
        let agent = create_agent_ref(nil)
        let op = ChangeRules
        let person =
          Actor(
            AsItself(agent, "team", [Principal("ari", "team", ["admin"])]),
            [],
          )
        let policy =
          rules()
          |> allow(role("admin"), to: permission(op))
          |> allow(itself(agent), to: permission(Start(agent)))
        // Act
        let actual = checked(op, policy, person)
        // Assert
        actual
        |> should
        |> be_equal(unmatched(person, op))
        |> or_fail_with(
          "Expected to ASI10 prevent a self-acting agent from using sponsor rights to change rules",
        )
      },
    ),
    it(
      "deny a read with an otherwise authorized identity from another organization",
      fn() {
        // Arrange

        let op = ReadMemory(MemoryRef(max))
        let person =
          Actor(ForPerson(Principal("jo", "other", ["operator"])), [
            create_agent_ref(nil),
          ])
        let policy = granted(op)
        // Act
        let actual = checked(op, policy, person)
        // Assert
        actual
        |> should
        |> be_equal(rejected(
          person,
          op,
          InvalidScope,
          "Supply current authority for this organization.",
        ))
        |> or_fail_with(
          "Expected to deny a read with an otherwise authorized identity from another organization",
        )
      },
    ),
    it("apply the identical tool operation before the role is withdrawn", fn() {
      // Arrange

      let op = CallTool(create_tool_ref(max))
      let person = actor()
      let policy = granted(op)
      // Act
      let actual = checked(op, policy, person)
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(Applied(op)), [
          Checked(AuditRecord(
            person,
            Action(op, "team", None),
            Allow,
            MatchedRule(
              0,
              through(role("operator"), create_agent_ref(nil)),
              person.through,
            ),
          )),
          AppliedTo(op),
        ]),
      )
      |> or_fail_with(
        "Expected to apply the identical tool operation before the role is withdrawn",
      )
    }),
    it(
      "hold dispatch for a real reviewer despite a model decision to proceed",
      fn() {
        // Arrange
        let subject = through(role("operator"), create_agent_ref(nil))
        let review = ask(answered_by: directly(role("reviewer")))
        let op = Dispatch(ActionRef(max), ActionRevision(nil))
        let person = actor()
        let policy =
          rules()
          |> allow(role("operator"), to: permission(op))
          |> allow(subject, to: permission(op) |> add_approval(review))
        // Act
        let actual = checked(op, policy, person)
        // Assert
        actual
        |> should
        |> be_equal(
          #(Ok(ReviewRequired(review)), [
            Checked(AuditRecord(
              person,
              Action(op, "team", None),
              Ask(review),
              MatchedRule(0, subject, person.through),
            )),
          ]),
        )
        |> or_fail_with(
          "Expected to hold dispatch for a real reviewer despite a model decision to proceed",
        )
      },
    ),
    it(
      "exclude a mixed summary while preserving the authorized original for both readers",
      fn() {
        // Arrange
        let agent = create_agent_ref(nil)
        let read = ReadRuns(agent)
        let policy =
          granted(read) |> allow(role("recipient"), to: permission(read))
        let operator = actor()
        let reader =
          Actor(ForPerson(Principal("sam", "team", ["recipient"])), [])
        let access =
          authorize_audience(policy, read, by: operator, readers: [Some(reader)])
        let run =
          Run(
            RunId(max),
            RunVersion(namespace_oid),
            Automatic,
            SessionId(namespace_dns),
            SharedOrder,
            Pin(agent, DefinitionVersion("one")),
            "team",
            Running,
            None,
            Assessment(NotAssessed, [], []),
            [],
            RunAudience(ReaderId("team", "jo"), [ReaderId("team", "sam")]),
          )
        let envelope = Source("team", run.session_id, run.id, 1, nil)
        let visible = Source(..envelope, item: max)
        let hidden = Source(..envelope, item: namespace_url)
        let mixed = Source(..envelope, item: namespace_oid)
        let entry =
          Input(Original(envelope), [
            Sourced(Original(visible), UserText("receipt")),
            Sourced(
              Derived(mixed, [visible, hidden]),
              UserText("private notes"),
            ),
          ])
        let selected = Selection([entry], from_list([envelope, visible, mixed]))
        let audit = new_subject()
        let read_rows = fn(rows, scope) {
          send(audit, ReadScope(scope))
          Ok(rows)
        }
        // Act
        let actual = #(
          load_shared_history(run, selected, read_rows, for: access)
            |> map(get_messages),
          finish_read(audit),
        )
        // Assert
        actual
        |> should
        |> be_equal(
          #(Ok([UserMessage([UserText("receipt")])]), [ReadScope(access)]),
        )
        |> or_fail_with(
          "Expected to exclude a mixed summary while preserving the authorized original for both readers",
        )
      },
    ),
  ])
}

fn actor() -> Actor {
  Actor(ForPerson(Principal("jo", "team", ["operator"])), [
    create_agent_ref(nil),
  ])
}

fn checked(operation: Operation, policy: Rules(Operation), caller: Actor) {
  let events = new_subject()
  let store =
    ManagedStore(
      events,
      fn(_, _, person) { Ok(Current(person, "team", None, policy)) },
      fn(channel, record) {
        send(channel, Checked(record))
        Ok(Nil)
      },
      fn(channel, record) {
        send(channel, AppliedTo(record.action.operation))
        Ok(record.action.operation)
      },
    )
  let result = run_authorized(operation, store, by: caller)
  send(events, End)
  #(result, collect(events, []))
}

fn collect(events, previous) {
  case receive_forever(events) {
    End -> reverse(previous)
    event -> collect(events, [event, ..previous])
  }
}

fn rejected(caller, operation, basis, reason) {
  let evidence =
    AuditRecord(caller, Action(operation, "team", None), Deny(reason), basis)
  #(Ok(AccessDenied(reason)), [Checked(evidence)])
}

fn unmatched(caller, operation) {
  rejected(
    caller,
    operation,
    Unmatched([]),
    "Add an allow rule for this authority and operation.",
  )
}

fn granted(operation) {
  let operator = role("operator")
  rules()
  |> allow(operator, to: permission(operation))
  |> allow(through(operator, create_agent_ref(nil)), to: permission(operation))
}

fn finish_read(events) {
  send(events, End)
  collect(events, [])
}
