//// Exercise destination identity, the transaction and the new audience.

import dream_access.{
  type Actor, type AudienceAccess, type AuditRecord, type Rules, Actor, AllRows,
  ForPerson, NoAudience, Principal, SharedAccess, add_approval, allow, anyone,
  ask, create_agent_ref, permission, role, rules,
}
import dream_agent/access.{type Operation, Handoff}
import dream_agent/agent.{
  type Agent, type AgentBinding, Destination, add_handoff, agent, create_binding,
  get_handoffs, has_handoff, instructions, model,
}
import dream_agent/authorization.{
  type ManagedAuthority, type ManagedResult, AccessDenied, Applied, Current,
  Inactive, ManagedStore, ReviewRequired,
}
import dream_agent/config.{
  type Pin, Pin, add_agent, add_provider, create_config, validate_config,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{
  type InputSource, type Run, InputSource, PerSourceOrder, ReaderId, Run,
  RunAudience, SharedOrder,
}
import dream_agent/goal.{Assessment, GoalRef, NotAssessed}
import dream_agent/handoff.{
  type HandoffRead, type HandoffRequest, type HandoffResult, type HandoffScope,
  type HandoffStore, HandoffRequest, HandoffScope, HandoffStore,
}
import dream_agent/history.{
  type Entry, type Selection, type Source, Derived, Input, Original, Selection,
  Source, Sourced, get_entries,
}
import dream_agent/identity.{
  type RunVersion, DefinitionVersion, RunId, RunVersion, SessionId,
}
import dream_agent/message.{Notice, UserText}
import dream_agent/outcome.{
  type Reason, Automatic, Completed, DefinitionUnavailable, Finished,
  HistoryDenied, OwnershipLost, RunChanged, RunFinished, Running, TextOutput,
  UnknownAgent,
}
import dream_agent/provider.{Model, ModelOptions}
import dream_agent/subagent.{TreeClaim}
import dream_errors.{type Error}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{type Uuid, max, namespace_oid, namespace_url, nil}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/option.{None, Some}
import gleam/set.{from_list}
import snippets/adapter.{adapter}
import snippets/destinations.{destinations}
import snippets/registered.{text_definition}
import snippets/transfer.{transfer}

type Journal {
  Journal(
    active: Pin,
    pending: List(InputSource),
    changes: List(#(Pin, Pin, InputSource)),
    audit: List(Operation),
  )
}

type Transaction {
  Transaction(
    authority: ManagedAuthority,
    scope: HandoffScope,
    journal: Subject(Journal),
  )
}

type Store =
  HandoffStore(Transaction, String, Nil)

type ResultValue =
  Result(ManagedResult(HandoffResult), Error(AgentError))

pub fn tests() -> TestSuite {
  describe("Session handoff", [
    it(
      "block a handoff missing a required recipient before reading any history",
      fn() {
        // Arrange
        let shared =
          RunAudience(ReaderId("team", "Lee"), [ReaderId("team", "Pat")])
        let before = Run(..request().run, audience: shared)
        let proposed = HandoffRequest(..request(), run: before)
        let environment =
          HandoffStore(
            ..store(permitted(), HandoffScope(..scope(), current: before)),
            read: fn(_, _) { panic as "incomplete read" },
          )

        // Act
        let actual = execute(proposed, environment)

        // Assert
        actual
        |> should
        |> be_equal(
          Error(unbound(HistoryDenied("Missing starter or required reader"))),
        )
        |> or_fail_with(
          "Expected the operation to block a handoff missing a required recipient before reading any history",
        )
      },
    ),
    it("retain the matching route and its description", fn() {
      // Arrange
      let source = agent(name: "one")

      // Act
      let actual = destinations(source, to: target(), description: "Invoices")

      // Assert
      actual
      |> should
      |> be_equal(#([Destination("worker", "Invoices")], True))
      |> or_fail_with(
        "Expected the operation to retain the matching route and its description",
      )
    }),
    it("distinguish targets with the same display name", fn() {
      // Arrange
      let source =
        agent(name: "one") |> add_handoff(to: target(), description: "Invoices")

      // Act
      let actual = has_handoff(source, to: instructions(target(), "Other"))

      // Assert
      actual
      |> should
      |> be_equal(False)
      |> or_fail_with(
        "Expected the operation to distinguish targets with the same display name",
      )
    }),
    it("keep the declaration order of multiple offered handoffs", fn() {
      // Arrange
      let source =
        agent(name: "one")
        |> add_handoff(to: target(), description: "Invoices")
        |> add_handoff(
          to: instructions(target(), "Other"),
          description: "Other",
        )

      // Act
      let actual = get_handoffs(source)

      // Assert
      actual
      |> should
      |> be_equal([
        Destination("worker", "Invoices"),
        Destination("worker", "Other"),
      ])
      |> or_fail_with(
        "Expected the operation to keep the declaration order of multiple offered handoffs",
      )
    }),
    it(
      "preserve per-source order, pending input and both speakers while removing mixed history",
      fn() {
        // Arrange
        let expected =
          HandoffRequest(
            ..request(),
            run: Run(..request().run, order: PerSourceOrder),
          )
        let environment =
          store(permitted(), HandoffScope(..scope(), current: expected.run))
        let next =
          Run(..expected.run, pin: pin(), version: RunVersion(namespace_url))
        let recorded =
          Journal(
            pin(),
            pending(),
            [#(expected.run.pin, pin(), expected.source)],
            [operation()],
          )

        // Act
        let actual = inspect(expected, environment)

        // Assert
        actual
        |> should
        |> be_equal(#(next, [visible()], recorded))
        |> or_fail_with(
          "Expected the operation to preserve per-source order, pending input and both speakers while removing mixed history",
        )
      },
    ),
    it(
      "preserve shared order, pending input and both speakers while removing mixed history",
      fn() {
        // Arrange
        let expected =
          HandoffRequest(
            ..request(),
            run: Run(..request().run, order: SharedOrder),
          )
        let environment =
          store(permitted(), HandoffScope(..scope(), current: expected.run))
        let next =
          Run(..expected.run, pin: pin(), version: RunVersion(namespace_url))
        let recorded =
          Journal(
            pin(),
            pending(),
            [#(expected.run.pin, pin(), expected.source)],
            [operation()],
          )

        // Act
        let actual = inspect(expected, environment)

        // Assert
        actual
        |> should
        |> be_equal(#(next, [visible()], recorded))
        |> or_fail_with(
          "Expected the operation to preserve shared order, pending input and both speakers while removing mixed history",
        )
      },
    ),
    it("record a refusal without reading or switching the session", fn() {
      // Arrange
      let environment =
        store(Inactive(reader(), "team", None, "revoked"), scope())

      // Act
      let actual = no_access(environment)

      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(AccessDenied("revoked")),
        Journal(request().run.pin, pending(), [], [operation()]),
      ))
      |> or_fail_with(
        "Expected the operation to record a refusal without reading or switching the session",
      )
    }),
    it("audit a required review without exposing the receiving history", fn() {
      // Arrange
      let review = ask(answered_by: role("owner"))
      let required = permission(operation()) |> add_approval(review)
      let environment =
        store(current(rules() |> allow(anyone(), to: required)), scope())

      // Act
      let actual = no_access(environment)

      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(ReviewRequired(review)),
        Journal(request().run.pin, pending(), [], [operation()]),
      ))
      |> or_fail_with(
        "Expected the operation to audit a required review without exposing the receiving history",
      )
    }),
    it("deny a superseded tree owner", fn() {
      // Arrange
      let environment =
        store(
          permitted(),
          HandoffScope(
            ..scope(),
            claim: TreeClaim(..request().claim, generation: 5),
          ),
        )

      // Act
      let actual = no_access(environment)

      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(problem(OwnershipLost)),
        Journal(request().run.pin, pending(), [], [operation()]),
      ))
      |> or_fail_with("Expected the operation to deny a superseded tree owner")
    }),
    it("reject a competing run version", fn() {
      // Arrange
      let environment =
        store(
          permitted(),
          HandoffScope(
            ..scope(),
            current: Run(..request().run, version: RunVersion(nil)),
          ),
        )

      // Act
      let actual = no_access(environment)

      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(problem(RunChanged)),
        Journal(request().run.pin, pending(), [], [operation()]),
      ))
      |> or_fail_with(
        "Expected the operation to reject a competing run version",
      )
    }),
    it("reject a changed session during handoff", fn() {
      // Arrange
      let environment =
        store(
          permitted(),
          HandoffScope(
            ..scope(),
            current: Run(..request().run, session_id: SessionId(nil)),
          ),
        )

      // Act
      let actual = no_access(environment)

      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(problem(RunChanged)),
        Journal(request().run.pin, pending(), [], [operation()]),
      ))
      |> or_fail_with(
        "Expected the operation to reject a changed session during handoff",
      )
    }),
    it("refuse a revoked recipient", fn() {
      // Arrange
      let environment =
        store(
          permitted(),
          HandoffScope(..scope(), audience: NoAudience("revoked")),
        )

      // Act
      let actual = no_access(environment)

      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(unbound(HistoryDenied("revoked"))),
        Journal(request().run.pin, pending(), [], [operation()]),
      ))
      |> or_fail_with("Expected the operation to refuse a revoked recipient")
    }),
    it("reject an audience from another organization", fn() {
      // Arrange
      let environment =
        store(
          permitted(),
          HandoffScope(
            ..scope(),
            audience: SharedAccess(
              AllRows(Actor(ForPerson(Principal("Lee", "elsewhere", [])), [])),
              [],
            ),
          ),
        )

      // Act
      let actual = no_access(environment)

      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(problem(RunChanged)),
        Journal(request().run.pin, pending(), [], [operation()]),
      ))
      |> or_fail_with(
        "Expected the operation to reject an audience from another organization",
      )
    }),
    it("reject a handoff after completion", fn() {
      // Arrange
      let outcome = Completed(TextOutput("done"))
      let ended = Run(..request().run, status: Finished(outcome))
      let environment =
        store(permitted(), HandoffScope(..scope(), current: ended))

      // Act
      let actual = execute(HandoffRequest(..request(), run: ended), environment)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunFinished(outcome))))
      |> or_fail_with(
        "Expected the operation to reject a handoff after completion",
      )
    }),
    it("reject an unavailable target before reading session content", fn() {
      // Arrange
      let missing =
        create_binding(target(), reference: create_agent_ref(namespace_url))
      let environment = store(permitted(), scope())

      // Act
      let actual =
        transfer(
          request(),
          environment,
          by: "Lee",
          to: missing,
          definition: text_definition(pin().version),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(unbound(UnknownAgent(create_agent_ref(namespace_url)))))
      |> or_fail_with(
        "Expected the operation to reject an unavailable target before reading session content",
      )
    }),
    it("reject a changed registration with the same agent reference", fn() {
      // Arrange
      let changed =
        create_binding(instructions(target(), "Other"), reference: pin().agent)
      let environment = store(permitted(), scope())

      // Act
      let actual =
        transfer(
          request(),
          environment,
          by: "Lee",
          to: changed,
          definition: text_definition(pin().version),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(unbound(DefinitionUnavailable)))
      |> or_fail_with(
        "Expected the operation to reject a changed registration with the same agent reference",
      )
    }),
    it("stop on a failed shared read before saving the transition", fn() {
      // Arrange
      let environment =
        HandoffStore(
          ..store(permitted(), scope()),
          read: fn(_, _) { Error(problem(HistoryDenied("missing"))) },
          save: fn(_, _, _) { panic as "write after failure" },
        )

      // Act
      let actual = execute(request(), environment)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(HistoryDenied("missing"))))
      |> or_fail_with(
        "Expected the operation to stop on a failed shared read before saving the transition",
      )
    }),
    it(
      "return a lease loss at the final save without publishing a new run",
      fn() {
        // Arrange
        let environment =
          HandoffStore(..store(permitted(), scope()), save: fn(_, _, _) {
            Error(problem(OwnershipLost))
          })

        // Act
        let actual = execute(request(), environment)

        // Assert
        actual
        |> should
        |> be_equal(Error(problem(OwnershipLost)))
        |> or_fail_with(
          "Expected the operation to return a lease loss at the final save without publishing a new run",
        )
      },
    ),
    it("require a new version for the change in active agent", fn() {
      // Arrange
      let environment =
        HandoffStore(..store(permitted(), scope()), save: fn(_, _, _) {
          Ok(request().run.version)
        })

      // Act
      let actual = execute(request(), environment)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunChanged)))
      |> or_fail_with(
        "Expected the operation to require a new version for the change in active agent",
      )
    }),
  ])
}

fn target() -> Agent(Nil, String, String) {
  agent(name: "worker")
  |> model(Model("example", "local", ModelOptions([])))
  |> instructions("Read invoices")
}

fn binding() -> AgentBinding(Nil, String, String) {
  target() |> create_binding(reference: create_agent_ref(max))
}

fn pin() -> Pin {
  Pin(create_agent_ref(max), DefinitionVersion("destination"))
}

fn request() -> HandoffRequest {
  let run =
    Run(
      RunId(nil),
      RunVersion(max),
      Automatic,
      SessionId(max),
      PerSourceOrder,
      Pin(create_agent_ref(nil), DefinitionVersion("original")),
      "team",
      Running,
      Some(GoalRef(nil)),
      Assessment(NotAssessed, [], []),
      [],
      RunAudience(ReaderId("team", "Lee"), []),
    )
  HandoffRequest(
    run,
    TreeClaim(RunId(max), namespace_oid, 4),
    InputSource("handoff", "selection"),
  )
}

fn operation() -> Operation {
  Handoff(request().run.id, pin())
}

fn reader() -> Actor {
  Actor(ForPerson(Principal("Lee", "team", ["staff"])), [])
}

fn audience() -> AudienceAccess {
  let agent =
    Actor(ForPerson(Principal("Lee", "team", ["staff"])), [pin().agent])
  SharedAccess(AllRows(agent), [AllRows(reader())])
}

fn current(policy: Rules(Operation)) -> ManagedAuthority {
  Current(reader(), "team", None, policy)
}

fn permitted() -> ManagedAuthority {
  current(rules() |> allow(anyone(), to: permission(operation())))
}

fn scope() -> HandoffScope {
  HandoffScope(request().run, request().claim, audience())
}

fn pending() -> List(InputSource) {
  [InputSource("chat", "one"), InputSource("message", "two")]
}

fn journal() -> Subject(Journal) {
  let entries = new_subject()
  send(entries, Journal(request().run.pin, pending(), [], []))
  entries
}

fn store(authority: ManagedAuthority, scope: HandoffScope) -> Store {
  let assert Ok(registry) =
    create_config()
    |> add_provider(adapter())
    |> add_agent(binding(), definition: text_definition(pin().version))
    |> validate_config
  let transaction = Transaction(authority, scope, journal())
  HandoffStore(
    registry,
    ManagedStore(transaction, load, record, apply_scope),
    read,
    save,
  )
}

fn load(
  transaction: Transaction,
  action: Operation,
  caller: String,
) -> Result(ManagedAuthority, Error(AgentError)) {
  case #(action, caller) == #(operation(), "Lee") {
    True -> Ok(transaction.authority)
    False -> Error(problem(RunChanged))
  }
}

fn record(
  transaction: Transaction,
  entry: AuditRecord(Operation),
) -> Result(Nil, Error(AgentError)) {
  let log = receive_forever(transaction.journal)
  send(
    transaction.journal,
    Journal(..log, audit: [entry.action.operation, ..log.audit]),
  )
  Ok(Nil)
}

fn apply_scope(
  transaction: Transaction,
  _entry: AuditRecord(Operation),
) -> Result(HandoffScope, Error(AgentError)) {
  Ok(transaction.scope)
}

fn source(id: Uuid) -> Source {
  Source("team", request().run.session_id, request().run.id, 1, id)
}

fn visible() -> Entry {
  Input(Original(source(nil)), [
    Sourced(Original(source(max)), Notice("earlier worker", "shared")),
  ])
}

fn read(
  query: HandoffRead(Transaction),
  access: AudienceAccess,
) -> Result(Selection, Error(AgentError)) {
  let mixed =
    Derived(source(namespace_url), [source(max), source(namespace_oid)])
  let entry =
    Input(Original(source(nil)), [
      Sourced(Original(source(max)), Notice("earlier worker", "shared")),
      Sourced(mixed, UserText("mixed summary")),
      Sourced(Original(source(namespace_oid)), UserText("private")),
    ])
  case
    #(query.current, query.destination, access)
    == #(query.transaction.scope.current, pin(), audience())
  {
    True ->
      Ok(Selection(
        [entry],
        from_list([source(nil), source(max), source(namespace_url)]),
      ))
    False -> Error(problem(HistoryDenied("different audience")))
  }
}

fn save(
  transaction: Transaction,
  expected: HandoffRequest,
  destination: Pin,
) -> Result(RunVersion, Error(AgentError)) {
  let log = receive_forever(transaction.journal)
  let transition = #(expected.run.pin, destination, expected.source)
  send(
    transaction.journal,
    Journal(..log, active: destination, changes: [transition, ..log.changes]),
  )
  Ok(RunVersion(namespace_url))
}

fn problem(reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(Some(request().run.id), None, reason))
}

fn unbound(reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, reason))
}

fn execute(request: HandoffRequest, store: Store) -> ResultValue {
  transfer(
    request,
    store,
    by: "Lee",
    to: binding(),
    definition: text_definition(pin().version),
  )
}

fn inspect(
  request: HandoffRequest,
  store: Store,
) -> #(Run, List(Entry), Journal) {
  let assert Ok(Applied(accepted)) = execute(request, store)
  #(
    accepted.run,
    get_entries(accepted.history),
    receive_forever(store.authority.transaction.journal),
  )
}

fn no_access(store: Store) -> #(ResultValue, Journal) {
  let guarded =
    HandoffStore(
      ..store,
      read: fn(_, _) { panic as "unauthorized read" },
      save: fn(_, _, _) { panic as "unauthorized write" },
    )
  let actual = execute(request(), guarded)
  #(actual, receive_forever(store.authority.transaction.journal))
}
