//// Check the protected callback and the audit boundary together.

import dream_access.{
  type Actor, type AuditRecord, type Principal, type Rules, Action, Actor, Allow,
  Ask, AuditRecord, Deny, ForPerson, GrantId, InvalidScope, MatchedRule,
  Principal, StandingInFor, Unmatched, add_approval, allow, anyone, ask,
  authorize_action, create_agent_ref, deny, owner, permission, role, rules,
  through,
}
import dream_agent/access.{type Operation, Dispatch, ReadConversation, ReadRuns}
import dream_agent/access_test.{operations}
import dream_agent/action.{ActionRef, ActionRevision}
import dream_agent/authorization.{
  type ManagedAuthority, type ManagedResult, type ManagedStore, AccessDenied,
  Applied, Current, Inactive, ManagedStore, ReviewRequired, run_authorized,
}
import dream_agent/error.{type AgentError, AgentError}
import dream_agent/identity.{SessionId}
import dream_agent/outcome.{OwnershipLost}
import dream_errors.{type Error, Conflict}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_url, nil}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/list.{fold, map, reverse}
import gleam/option.{None, Some}
import snippets/managed_dispatch.{save_dispatch}

type Trace {
  Loaded(Operation, String)
  Recorded(AuditRecord(Operation))
  Changed(Operation)
  Finished
}

type Response =
  Result(ManagedResult(Operation), Error(AgentError))

type Transaction {
  Transaction(source: ManagedAuthority, events: Subject(Trace))
}

type Store =
  ManagedStore(Transaction, String, Operation)

pub fn tests() -> TestSuite {
  describe("Current authority for managed operations", [
    it("route every managed operation through one current rule list", fn() {
      // Arrange
      let requests = operations()
      let policy = fold(requests, rules(), permit)
      let store = create_store(Current(person(), "red", None, policy))
      let expected = map(requests, applied)

      // Act
      let actual = map(requests, execute(_, store))

      // Assert
      actual
      |> should
      |> be_equal(expected)
      |> or_fail_with(
        "Expected the exact operation as the protected callback result",
      )
    }),
    it("record that the direct conversation owner needed no rule", fn() {
      // Arrange
      let store = personal(rules())
      let operation = conversation()
      let expected = [
        Loaded(operation, "signed"),
        Recorded(AuditRecord(
          person(),
          Action(operation, "red", Some("lee")),
          Allow,
          Unmatched([]),
        )),
        Changed(operation),
      ]

      // Act
      let actual = observe_operation(store, operation)

      // Assert
      actual
      |> should
      |> be_equal(#(Ok(Applied(operation)), expected))
      |> or_fail_with(
        "Keep the resolved owner and the absence of a matching rule",
      )
    }),
    it("keep the journal closed to the session owner without a rule", fn() {
      // Arrange
      let store = personal(rules())

      // Act
      let actual = execute(journal(), store)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(AccessDenied("Add an allow rule for this authority and operation.")),
      )
      |> or_fail_with("Opening the conversation grants no journal rights")
    }),
    it("allow an owner to read a journal with a matching rule", fn() {
      // Arrange
      let store = personal(rules() |> allow(owner(), to: permission(journal())))

      // Act
      let actual = execute(journal(), store)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Applied(journal())))
      |> or_fail_with("The journal must apply its own rule")
    }),
    it(
      "preserve a conversation denial even for an authorized journal reader",
      fn() {
        // Arrange
        let policy =
          rules()
          |> allow(role("staff"), to: permission(journal()))
          |> deny(owner(), to: permission(conversation()))
        let store = personal(policy)
        let assert Ok(Applied(_)) = execute(journal(), store)

        // Act
        let actual = execute(conversation(), store)

        // Assert
        actual
        |> should
        |> be_equal(Ok(AccessDenied("An explicit deny rule applies.")))
        |> or_fail_with("A journal rule cannot bypass a conversation denial")
      },
    ),
    it("retain a conversation owner's explicit review requirement", fn() {
      // Arrange
      let review = ask(answered_by: role("reviewer"))
      let entry = permission(conversation()) |> add_approval(review)
      let store = personal(rules() |> allow(owner(), to: entry))

      // Act
      let actual = execute(conversation(), store)

      // Assert
      actual
      |> should
      |> be_equal(Ok(ReviewRequired(review)))
      |> or_fail_with("Ownership cannot skip an explicit review")
    }),
    it(
      "keep another person's conversation closed even to a journal reader",
      fn() {
        // Arrange
        let policy = rules() |> allow(role("staff"), to: permission(journal()))
        let store = create_store(Current(person(), "red", Some("sam"), policy))

        // Act
        let actual = execute(conversation(), store)

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(AccessDenied("Add an allow rule for this authority and operation.")),
        )
        |> or_fail_with("A journal rule cannot provide missing ownership")
      },
    ),
    it("keep an owner-only journal rule out of another person's run", fn() {
      // Arrange
      let policy = rules() |> allow(owner(), to: permission(journal()))
      let store = create_store(Current(person(), "red", Some("sam"), policy))

      // Act
      let actual = execute(journal(), store)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(AccessDenied("Add an allow rule for this authority and operation.")),
      )
      |> or_fail_with("Resolve each resource owner before applying a rule")
    }),
    it("reject the same owner identifier in another organization", fn() {
      // Arrange
      let store = create_store(Current(person(), "blue", Some("lee"), rules()))

      // Act
      let actual = execute(conversation(), store)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(AccessDenied("Supply current authority for this organization.")),
      )
      |> or_fail_with("An invalid scope never invokes owner access")
    }),
    it("reject an inactive conversation owner", fn() {
      // Arrange
      let store =
        create_store(Inactive(
          person(),
          "red",
          Some("lee"),
          "Membership removed",
        ))

      // Act
      let actual = execute(conversation(), store)

      // Assert
      actual
      |> should
      |> be_equal(Ok(AccessDenied("Membership removed")))
      |> or_fail_with("Revocation must survive a matching identity")
    }),
    it("require delegated permission to reopen a person's conversation", fn() {
      // Arrange
      let actor = Actor(ForPerson(member()), [create_agent_ref(nil)])
      let store = create_store(Current(actor, "red", Some("lee"), rules()))

      // Act
      let actual = execute(conversation(), store)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(AccessDenied("Add an allow rule for this authority and operation.")),
      )
      |> or_fail_with("The agent cannot borrow a direct personal exception")
    }),
    it("apply a conversation grant without expanding journal access", fn() {
      // Arrange
      let policy =
        rules() |> allow(role("staff"), to: permission(conversation()))
      let store = create_store(Current(person(), "red", Some("sam"), policy))
      let assert Ok(Applied(_)) = execute(conversation(), store)

      // Act
      let actual = execute(journal(), store)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(AccessDenied("Add an allow rule for this authority and operation.")),
      )
      |> or_fail_with("The conversation grant must not apply to the journal")
    }),
    it("record the exact caller path, target and rule before dispatch", fn() {
      // Arrange
      let store = create_store(current())
      let expected = [
        Loaded(dispatch(), "signed"),
        Recorded(AuditRecord(
          person(),
          Action(dispatch(), "red", Some("lee")),
          Allow,
          MatchedRule(0, role("staff"), []),
        )),
        Changed(dispatch()),
      ]

      // Act
      let actual = observe(store)

      // Assert
      actual
      |> should
      |> be_equal(#(Ok(Applied(dispatch())), expected))
      |> or_fail_with(
        "Expected one audit record before the local dispatch write",
      )
    }),
    it("refuse a revoked grant even after an earlier successful check", fn() {
      // Arrange
      let agent = create_agent_ref(nil)
      let actor = Actor(StandingInFor(member(), GrantId("case")), [agent])
      let policy =
        rules()
        |> allow(anyone(), to: permission(dispatch()))
        |> allow(through(anyone(), agent), to: permission(dispatch()))
      let assert Allow =
        authorize_action(policy, actor, Action(dispatch(), "red", None))
      let revoked = create_store(Inactive(actor, "red", None, "Grant revoked"))
      let expected =
        AuditRecord(
          actor,
          Action(dispatch(), "red", None),
          Deny("Grant revoked"),
          InvalidScope,
        )

      // Act
      let actual = observe(revoked)

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(AccessDenied("Grant revoked")), [
          Loaded(dispatch(), "signed"),
          Recorded(expected),
        ]),
      )
      |> or_fail_with("Expected the scoped refusal with no protected write")
    }),
    it("keep the current review requirement without dispatching", fn() {
      // Arrange
      let approval = ask(answered_by: role("reviewer"))
      let policy =
        rules()
        |> allow(anyone(), to: add_approval(permission(dispatch()), approval))
      let store = create_store(Current(person(), "red", None, policy))
      let proof =
        AuditRecord(
          person(),
          Action(dispatch(), "red", None),
          Ask(approval),
          MatchedRule(0, anyone(), []),
        )

      // Act
      let actual = observe(store)

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(ReviewRequired(approval)), [
          Loaded(dispatch(), "signed"),
          Recorded(proof),
        ]),
      )
      |> or_fail_with("Expected the harness to receive the review requirement")
    }),
    it("refuse a different revision of the same intended action", fn() {
      // Arrange
      let store = create_store(current())
      let replacement = Dispatch(ActionRef(nil), ActionRevision(namespace_url))

      // Act
      let actual = execute(replacement, store)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(AccessDenied("Add an allow rule for this authority and operation.")),
      )
      |> or_fail_with("Expected authorization to cover the exact revision")
    }),
    it("reject a caller in another organization before the callback", fn() {
      // Arrange
      let policy = permit(rules(), dispatch())
      let store = create_store(Current(person(), "blue", None, policy))

      // Act
      let actual = execute(dispatch(), store)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(AccessDenied("Supply current authority for this organization.")),
      )
      |> or_fail_with("Expected Dream Access to check organization scope")
    }),
    it(
      "preserve an authority source failure without running the operation",
      fn() {
        // Arrange
        let store = ManagedStore(..create_store(current()), load: unavailable)

        // Act
        let actual = observe(store)

        // Assert
        actual
        |> should
        |> be_equal(#(Error(failure()), []))
        |> or_fail_with("Expected no operation when the authority source fails")
      },
    ),
    it("prevent dispatch when the audit write fails", fn() {
      // Arrange
      let store = ManagedStore(..create_store(current()), record: rejected)

      // Act
      let actual = observe(store)

      // Assert
      actual
      |> should
      |> be_equal(#(Error(failure()), [Loaded(dispatch(), "signed")]))
      |> or_fail_with("Expected the audit failure to stop dispatch")
    }),
    it("propagate a protected write failure to the transaction owner", fn() {
      // Arrange
      let store = ManagedStore(..create_store(current()), apply: failed)

      // Act
      let actual = execute(dispatch(), store)

      // Assert
      actual
      |> should
      |> be_equal(Error(failure()))
      |> or_fail_with(
        "Expected the caller to be able to roll back the transaction",
      )
    }),
  ])
}

fn permit(policy: Rules(Operation), operation: Operation) -> Rules(Operation) {
  allow(policy, anyone(), to: permission(operation))
}

fn applied(operation: Operation) -> Response {
  Ok(Applied(operation))
}

fn execute(operation: Operation, store: Store) -> Response {
  run_authorized(operation, store, by: "signed")
}

fn member() -> Principal {
  Principal("lee", "red", ["staff"])
}

fn person() -> Actor {
  Actor(ForPerson(member()), [])
}

fn conversation() -> Operation {
  ReadConversation(SessionId(nil))
}

fn journal() -> Operation {
  ReadRuns(create_agent_ref(nil))
}

fn personal(policy: Rules(Operation)) -> Store {
  create_store(Current(person(), "red", Some("lee"), policy))
}

fn dispatch() -> Operation {
  Dispatch(ActionRef(nil), ActionRevision(max))
}

fn current() -> ManagedAuthority {
  let policy = rules() |> allow(role("staff"), to: permission(dispatch()))
  Current(person(), "red", Some("lee"), policy)
}

fn create_store(authority: ManagedAuthority) -> Store {
  ManagedStore(Transaction(authority, new_subject()), load, record, apply)
}

fn load(
  transaction: Transaction,
  operation: Operation,
  by: String,
) -> Result(ManagedAuthority, Error(AgentError)) {
  send(transaction.events, Loaded(operation, by))
  Ok(transaction.source)
}

fn record(
  transaction: Transaction,
  proof: AuditRecord(Operation),
) -> Result(Nil, Error(AgentError)) {
  send(transaction.events, Recorded(proof))
  Ok(Nil)
}

fn apply(
  transaction: Transaction,
  proof: AuditRecord(Operation),
) -> Result(Operation, Error(AgentError)) {
  send(transaction.events, Changed(proof.action.operation))
  Ok(proof.action.operation)
}

fn observe(store: Store) -> #(Response, List(Trace)) {
  let result =
    save_dispatch(
      ActionRef(nil),
      store,
      revision: ActionRevision(max),
      by: "signed",
    )
  collect_result(result, store)
}

fn observe_operation(
  store: Store,
  operation: Operation,
) -> #(Response, List(Trace)) {
  collect_result(execute(operation, store), store)
}

fn collect_result(result: Response, store: Store) -> #(Response, List(Trace)) {
  let events = store.transaction.events
  send(events, Finished)
  #(result, collect(events, []))
}

fn collect(events: Subject(Trace), found: List(Trace)) -> List(Trace) {
  case receive_forever(events) {
    Finished -> reverse(found)
    event -> collect(events, [event, ..found])
  }
}

fn unavailable(
  _: Transaction,
  _: Operation,
  _: String,
) -> Result(ManagedAuthority, Error(AgentError)) {
  Error(failure())
}

fn rejected(
  _: Transaction,
  _: AuditRecord(Operation),
) -> Result(Nil, Error(AgentError)) {
  Error(failure())
}

fn failed(
  _: Transaction,
  _: AuditRecord(Operation),
) -> Result(Operation, Error(AgentError)) {
  Error(failure())
}

fn failure() -> Error(AgentError) {
  Conflict("Owner changed", AgentError(None, None, OwnershipLost))
}
