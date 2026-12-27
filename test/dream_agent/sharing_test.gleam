//// Verify recipient access separately from operations and human decisions.

import dream_access.{
  type Actor, type AudienceAccess, type Principal, type Rules, type Verdict,
  Action, Actor, AllRows, Allow, AsItself, Deny, ForPerson, NoAudience,
  Principal, SharedAccess, allow, authorize_action, authorize_audience,
  create_agent_ref, permission, role, rules, through,
}
import dream_agent/access.{type Operation, ApproveAction, Dispatch, ReadRuns}
import dream_agent/action.{ActionRef, ActionRevision}
import dream_agent/audit.{
  type AuditRecord, AuditRecord, AuditStore, Closed, Opened, load_audit_records,
}
import dream_agent/config.{Pin}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{type Run, ReaderId, Run, RunAudience, SharedOrder}
import dream_agent/goal.{Assessment, NotAssessed}
import dream_agent/history.{
  type Selection, Input, Original, Selection, Source, Sourced, get_messages,
}
import dream_agent/identity.{
  type DecisionId, DecisionId, DefinitionVersion, RunId, RunVersion, SessionId,
}
import dream_agent/message.{type Message, UserMessage, UserText}
import dream_agent/outcome.{Automatic, DecisionApproved, HistoryDenied, Running}
import dream_agent/replay.{Available}
import dream_agent/sharing.{SharedAuditStore}
import dream_errors.{type Error}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_dns, namespace_oid, namespace_url, nil}
import gleam/option.{None, Some}
import gleam/result.{map}
import gleam/set.{from_list}
import gleam/time/timestamp.{from_unix_seconds}
import snippets/shared_audit.{shared_audit}
import snippets/shared_history.{shared_history}

type Records =
  List(AuditRecord(String))

pub fn tests() -> TestSuite {
  describe("Shared readers", [
    it(
      "withhold the proposal from an unassigned reviewer with the same role",
      fn() {
        // Arrange
        let another = Principal(..reviewer(), id: "another")
        // Act
        let actual = inspect_detail(detailed_record(), another)
        // Assert
        actual
        |> should
        |> be_equal(denied("Private proposal"))
        |> or_fail_with(
          "Expected the assigned identity as well as current authority",
        )
      },
    ),
    it(
      "show the proposed action to the assigned reviewer outside the audience",
      fn() {
        // Arrange
        let row = detailed_record()
        // Act
        let actual = inspect_detail(row, reviewer())
        // Assert
        actual
        |> should
        |> be_equal(Ok([row]))
        |> or_fail_with("Expected the assigned reviewer to see the proposal")
      },
    ),
    it("keep decision detail private from the receipt reader", fn() {
      // Arrange
      let row = detailed_record()
      // Act
      let actual = inspect_detail(row, reader())
      // Assert
      actual
      |> should
      |> be_equal(denied("Private proposal"))
      |> or_fail_with(
        "Expected receipt access alone to grant no proposal access",
      )
    }),
    it(
      "withdraw proposal visibility when the assigned reviewer loses the role",
      fn() {
        // Arrange
        let former = Principal(..reviewer(), roles: [])
        // Act
        let actual = inspect_detail(detailed_record(), former)
        // Assert
        actual
        |> should
        |> be_equal(denied("Private proposal"))
        |> or_fail_with("Expected the current role to govern the proposal")
      },
    ),
    it("refuse the shared audit after a recipient loses the read grant", fn() {
      // Arrange
      let former = Actor(ForPerson(Principal(..reader(), roles: [])), [])
      let access =
        authorize_audience(
          permissions(),
          ReadRuns(shared_run().pin.agent),
          by: starter(),
          readers: [Some(former)],
        )
      // Act
      let actual = inspect_shared([detailed_record()], reader(), access)
      // Assert
      actual
      |> should
      |> be_equal(denied("Add an allow rule for this authority and operation."))
      |> or_fail_with("Expected every recipient to retain current access")
    }),
    it("show the receipt without authorizing dispatch or approval", fn() {
      // Arrange
      let refusal = Deny("Add an allow rule for this authority and operation.")

      // Act
      let actual = check_receipt(reader())

      // Assert
      actual
      |> should
      |> be_equal(#(Ok([UserMessage([UserText("received")])]), refusal, refusal))
      |> or_fail_with(
        "Expected the operation to show the receipt without authorizing dispatch or approval",
      )
    }),
    it("authorize a reviewer independently of output membership", fn() {
      // Arrange
      let decision =
        Action(
          ApproveAction(ActionRef(namespace_url), ActionRevision(max)),
          "red",
          None,
        )
      let actor = Actor(ForPerson(reviewer()), [])

      // Act
      let actual = #(
        authorize_action(permissions(), actor, decision),
        shared_run().audience,
      )

      // Assert
      actual
      |> should
      |> be_equal(#(
        Allow,
        RunAudience(ReaderId("red", "creator"), [ReaderId("red", "pat")]),
      ))
      |> or_fail_with(
        "Expected the operation to authorize a reviewer independently of output membership",
      )
    }),
    it("require separate permission to read the decision audit", fn() {
      // Arrange
      let audience = audience()

      // Act
      let actual = inspect_shared([closed()], reviewer(), audience)

      // Assert
      actual
      |> should
      |> be_equal(denied("Access refused"))
      |> or_fail_with(
        "Expected the operation to require separate permission to read the decision audit",
      )
    }),
    it("retain the entire receiving audience for authorized audit output", fn() {
      // Arrange
      let events = [opened(), closed()]

      // Act
      let actual = inspect_shared(events, reader(), audience())

      // Assert
      actual
      |> should
      |> be_equal(Ok(events))
      |> or_fail_with(
        "Expected the operation to retain the entire receiving audience for authorized audit output",
      )
    }),
    it("reject an audit for a different run", fn() {
      // Arrange
      let event = AuditRecord(..opened(), run_id: RunId(nil))

      // Act
      let actual = inspect_shared([event], reader(), audience())

      // Assert
      actual
      |> should
      |> be_equal(denied("Decision audit scope mismatch"))
      |> or_fail_with(
        "Expected the operation to reject an audit for a different run",
      )
    }),
    it("reject a cross-organization audit caller before any read", fn() {
      // Arrange
      let foreign = Principal(..reader(), organization: "blue")

      // Act
      let actual = inspect_shared([], foreign, audience())

      // Assert
      actual
      |> should
      |> be_equal(denied("Audit requester belongs to another organization"))
      |> or_fail_with(
        "Expected the operation to reject a cross-organization audit caller before any read",
      )
    }),
    it("block shared audit details when a recipient is missing", fn() {
      // Arrange
      let restricted = SharedAccess(AllRows(starter()), [])

      // Act
      let actual = inspect_shared([opened()], reader(), restricted)

      // Assert
      actual
      |> should
      |> be_equal(denied("Missing starter or required reader"))
      |> or_fail_with(
        "Expected the operation to block shared audit details when a recipient is missing",
      )
    }),
    it("refuse shared history when there is no audience grant", fn() {
      // Arrange
      let none = NoAudience("revoked")

      // Act
      let actual = receipt(none)

      // Assert
      actual
      |> should
      |> be_equal(denied("revoked"))
      |> or_fail_with(
        "Expected the operation to refuse shared history when there is no audience grant",
      )
    }),
    it(
      "refuse a foreign actor even when every expected reader is present",
      fn() {
        // Arrange
        let foreign =
          AllRows(Actor(ForPerson(Principal("other", "other", [])), []))
        let access =
          SharedAccess(AllRows(starter()), [
            AllRows(Actor(ForPerson(reader()), [])),
            foreign,
          ])

        // Act
        let actual = receipt(access)

        // Assert
        actual
        |> should
        |> be_equal(denied("Readers belong to different organizations"))
        |> or_fail_with(
          "Expected the operation to refuse a foreign actor even when every expected reader is present",
        )
      },
    ),
    it("reject a substituted reader even with identical roles", fn() {
      // Arrange
      let changed = Actor(ForPerson(Principal(..reader(), id: "sam")), [])
      let access = SharedAccess(AllRows(starter()), [AllRows(changed)])

      // Act
      let actual = receipt(access)

      // Assert
      actual
      |> should
      |> be_equal(denied("Missing starter or required reader"))
      |> or_fail_with(
        "Expected the operation to reject a substituted reader even with identical roles",
      )
    }),
    it(
      "require the starter even when an independent agent has its own grant",
      fn() {
        // Arrange
        let independent = Actor(AsItself(create_agent_ref(max), "red", []), [])
        let access =
          SharedAccess(AllRows(independent), [
            AllRows(Actor(ForPerson(reader()), [])),
          ])

        // Act
        let actual = receipt(access)

        // Assert
        actual
        |> should
        |> be_equal(denied("Missing starter or required reader"))
        |> or_fail_with(
          "Expected the operation to require the starter even when an independent agent has its own grant",
        )
      },
    ),
    it("honor a role withdrawal after acceptance", fn() {
      // Arrange
      let former = Actor(ForPerson(Principal(..reader(), roles: [])), [])
      let access =
        authorize_audience(
          permissions(),
          ReadRuns(shared_run().pin.agent),
          by: starter(),
          readers: [Some(former)],
        )

      // Act
      let actual = receipt(access)

      // Assert
      actual
      |> should
      |> be_equal(denied("Add an allow rule for this authority and operation."))
      |> or_fail_with(
        "Expected the operation to honor a role withdrawal after acceptance",
      )
    }),
  ])
}

fn reader() -> Principal {
  Principal("pat", "red", ["auditor"])
}

fn reviewer() -> Principal {
  Principal("lee", "red", ["reviewer"])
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
    None,
    [],
    None,
  )
}

fn closed() -> AuditRecord(String) {
  AuditRecord(
    ..opened(),
    event_id: namespace_oid,
    position: 2,
    actor: "lee",
    event: Closed(DecisionApproved),
  )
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

fn denied(reason: String) -> Result(value, Error(AgentError)) {
  Error(
    agent_error_to_dream_error(AgentError(None, None, HistoryDenied(reason))),
  )
}

fn shared_run() -> Run {
  Run(
    RunId(max),
    RunVersion(namespace_oid),
    Automatic,
    SessionId(namespace_dns),
    SharedOrder,
    Pin(create_agent_ref(max), DefinitionVersion("one")),
    "red",
    Running,
    None,
    Assessment(NotAssessed, [], []),
    [],
    RunAudience(ReaderId("red", "creator"), [ReaderId("red", "pat")]),
  )
}

fn starter() -> Actor {
  Actor(ForPerson(Principal("creator", "red", ["creator"])), [
    create_agent_ref(max),
  ])
}

fn audience() -> AudienceAccess {
  SharedAccess(AllRows(starter()), [AllRows(Actor(ForPerson(reader()), []))])
}

fn shared_records(
  rows: Records,
  run: Run,
  key: DecisionId,
  person: Principal,
  access: AudienceAccess,
) -> Result(Records, Error(AgentError)) {
  case #(access, run) == #(audience(), shared_run()) {
    True -> read(rows, key, person)
    False -> denied("Wrong scope")
  }
}

fn inspect_shared(
  rows: Records,
  person: Principal,
  access: AudienceAccess,
) -> Result(Records, Error(AgentError)) {
  shared_audit(
    shared_run(),
    SharedAuditStore(rows, shared_records),
    decision: DecisionId(nil),
    by: person,
    for: access,
  )
}

fn read_receipt(
  _journal: Nil,
  access: AudienceAccess,
) -> Result(Selection, Error(AgentError)) {
  let source = Source("red", shared_run().session_id, shared_run().id, 1, nil)
  let item = Source(..source, item: max)
  let data =
    Input(Original(source), [Sourced(Original(item), UserText("received"))])
  case access == audience() {
    True -> Ok(Selection([data], from_list([source, item])))
    False -> denied("Unexpected permission")
  }
}

fn receipt(access: AudienceAccess) -> Result(List(Message), Error(AgentError)) {
  shared_history(shared_run(), Nil, read_receipt, access) |> map(get_messages)
}

fn permissions() -> Rules(Operation) {
  let action = ActionRef(namespace_url)
  let revision = ActionRevision(max)
  let read = ReadRuns(shared_run().pin.agent)
  rules()
  |> allow(role("reviewer"), to: permission(ApproveAction(action, revision)))
  |> allow(role("operator"), to: permission(Dispatch(action, revision)))
  |> allow(role("creator"), to: permission(read))
  |> allow(
    through(role("creator"), shared_run().pin.agent),
    to: permission(read),
  )
  |> allow(role("auditor"), to: permission(read))
}

fn check_receipt(
  person: Principal,
) -> #(Result(List(Message), Error(AgentError)), Verdict, Verdict) {
  let actor = Actor(ForPerson(person), [])
  let read = ReadRuns(shared_run().pin.agent)
  let next =
    authorize_audience(permissions(), read, by: starter(), readers: [
      Some(actor),
    ])
  let action = ActionRef(namespace_url)
  let revision = ActionRevision(max)
  let dispatch = Action(Dispatch(action, revision), "red", None)
  let review = Action(ApproveAction(action, revision), "red", None)
  #(
    receipt(next),
    authorize_action(permissions(), actor, dispatch),
    authorize_action(permissions(), actor, review),
  )
}

fn detailed_record() {
  AuditRecord(..opened(), detail: Some(Available("refund receipt A")))
}

fn inspect_detail(row, person) {
  load_audit_records(DecisionId(nil), AuditStore(row, read_detail), by: person)
}

fn read_detail(row, key, person: Principal) {
  let decision =
    Action(
      ApproveAction(ActionRef(namespace_url), ActionRevision(max)),
      "red",
      None,
    )
  let verdict =
    authorize_action(permissions(), Actor(ForPerson(person), []), decision)
  let current = #(key, person.id, person.organization, verdict)
  let assigned = reviewer()
  case
    current == #(DecisionId(nil), assigned.id, assigned.organization, Allow)
  {
    True -> Ok([row])
    False -> denied("Private proposal")
  }
}
