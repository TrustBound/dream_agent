//// Exercise helper storage and typed recovery without a running supervisor.

import dream_access.{create_agent_ref}
import dream_agent/agent.{type AgentBinding, agent, create_binding, model}
import dream_agent/config.{
  type Definition, type StoredInput, Pin, StoredInput, add_agent,
  add_historical_agent, add_provider, create_config, validate_config,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{PerSourceOrder, Run, SharedOrder}
import dream_agent/goal.{Assessment, NotAssessed}
import dream_agent/identity.{
  type RunId, DefinitionVersion, RunId, RunVersion, SessionId,
}
import dream_agent/limit.{
  AgentLimit, CountExecuting, HelperBudget, RequestCap, ResolvedControls, Shape,
  create_budget,
}
import dream_agent/outcome.{
  type Reason, Automatic, Cancelled, Completed, DefinitionUnavailable, Finished,
  HistoryDenied, LimitReached, Manual, OutputPending, OwnershipLost, RunChanged,
  RunFinished, Running, TextOutput, UnknownAgent, Waiting,
}
import dream_agent/provider.{Model, ModelOptions}
import dream_agent/subagent.{
  type Child, type HelperStore, type Parent, type TreeClaim, Child, HelperStore,
  Parent, TreeClaim, get_child, start_helper,
}
import dream_errors.{type Error}
import dream_uuid.{max, namespace_dns, namespace_oid, namespace_url, nil}
import gleam/option.{None, Some}
import snippets/adapter.{adapter}
import snippets/helper_journal.{ask_helper, deliver, recover}
import snippets/registered.{text_definition}

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}

pub fn tests() -> TestSuite {
  describe("Helper journals", [
    it("start a bound helper with its own durable ID", fn() {
      // Arrange
      let store = commands(child())

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Ok(child().run.id))
      |> or_fail_with(
        "Expected to start a bound helper with its own durable ID",
      )
    }),
    it("preserve the accepted journal and inherited budgets", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )

      // Act
      let actual = get_child(helper)

      // Assert
      actual
      |> should
      |> be_equal(child())
      |> or_fail_with(
        "Expected to preserve the accepted journal and inherited budgets",
      )
    }),
    it("refuse a finished parent before calling the writer", fn() {
      // Arrange
      let end = Cancelled("lee", "done")
      let source =
        Parent(..parent(), run: Run(..parent().run, status: Finished(end)))

      // Act
      let actual =
        ask_helper(
          source,
          commands(child()),
          binding(),
          definition(),
          "question",
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunFinished(end))))
      |> or_fail_with(
        "Expected to refuse a finished parent before calling the writer",
      )
    }),
    it("require a parked parent to resume before spawning", fn() {
      // Arrange
      let source =
        Parent(..parent(), run: Run(..parent().run, status: Waiting([])))

      // Act
      let actual =
        ask_helper(
          source,
          commands(child()),
          binding(),
          definition(),
          "question",
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to require a parked parent to resume before spawning",
      )
    }),
    it("return a lost claim without accepting a helper", fn() {
      // Arrange
      let source = Parent(..parent(), claim: fresh())

      // Act
      let actual =
        ask_helper(
          source,
          commands(child()),
          binding(),
          definition(),
          "question",
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, OwnershipLost)))
      |> or_fail_with(
        "Expected to return a lost claim without accepting a helper",
      )
    }),
    it("propagate the tree limit from the locked writer", fn() {
      // Arrange
      let current = commands(child())
      let store =
        HelperStore(..current, start: fn(_, source: Parent, _) {
          Error(problem(
            source.run.id,
            LimitReached(AgentLimit(source.controls.shape.concurrent_agents)),
          ))
        })

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, LimitReached(AgentLimit(20)))))
      |> or_fail_with(
        "Expected to propagate the tree limit from the locked writer",
      )
    }),
    it("reject an unregistered helper before storage", fn() {
      // Arrange
      let other: AgentBinding(String, String, String) =
        agent(name: "other") |> create_binding(reference: create_agent_ref(nil))

      // Act
      let actual =
        ask_helper(parent(), commands(child()), other, definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(unbound(UnknownAgent(create_agent_ref(nil)))))
      |> or_fail_with(
        "Expected to reject an unregistered helper before storage",
      )
    }),
    it("reject a definition other than the active one at admission", fn() {
      // Arrange
      let old = text_definition(DefinitionVersion("old"))

      // Act
      let actual =
        ask_helper(parent(), commands(child()), binding(), old, "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(unbound(DefinitionUnavailable)))
      |> or_fail_with(
        "Expected to reject a definition other than the active one at admission",
      )
    }),
    it("reject a different immediate parent on admission", fn() {
      // Arrange
      let item = child()
      let store = commands(Child(..item, parent: RunId(max)))

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to reject a different immediate parent on admission",
      )
    }),
    it("reject a different tree on admission", fn() {
      // Arrange
      let item = child()
      let store = commands(Child(..item, root: RunId(nil)))

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with("Expected to reject a different tree on admission")
    }),
    it("reject the parent ID reused as a child on admission", fn() {
      // Arrange
      let item = child()
      let store = commands(Child(..item, run: Run(..item.run, id: item.parent)))

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to reject the parent ID reused as a child on admission",
      )
    }),
    it("reject the lead ID reused as a child on admission", fn() {
      // Arrange
      let item = child()
      let store = commands(Child(..item, run: Run(..item.run, id: item.root)))

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to reject the lead ID reused as a child on admission",
      )
    }),
    it("reject a reused parent session on admission", fn() {
      // Arrange
      let item = child()
      let store =
        commands(
          Child(
            ..item,
            run: Run(..item.run, session_id: parent().run.session_id),
          ),
        )

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with("Expected to reject a reused parent session on admission")
    }),
    it("reject a different organization on admission", fn() {
      // Arrange
      let item = child()
      let store =
        commands(Child(..item, run: Run(..item.run, organization: "elsewhere")))

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to reject a different organization on admission",
      )
    }),
    it("reject a different driver on admission", fn() {
      // Arrange
      let item = child()
      let store = commands(Child(..item, run: Run(..item.run, driver: Manual)))

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with("Expected to reject a different driver on admission")
    }),
    it("reject a substituted registration on admission", fn() {
      // Arrange
      let item = child()
      let store =
        commands(Child(..item, run: Run(..item.run, pin: parent().run.pin)))

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to reject a substituted registration on admission",
      )
    }),
    it("reject a dropped budget on admission", fn() {
      // Arrange
      let item = child()
      let store =
        commands(
          Child(
            ..item,
            controls: ResolvedControls(..item.controls, inherited: []),
          ),
        )

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with("Expected to reject a dropped budget on admission")
    }),
    it("return the final output once the new owner records the report", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let store = commands(finished())

      // Act
      let actual = deliver(helper, store, fresh())

      // Assert
      actual
      |> should
      |> be_equal(Ok("answer"))
      |> or_fail_with(
        "Expected to return the final output once the new owner records the report",
      )
    }),
    it("recover a committed child after takeover and deliver its report", fn() {
      // Arrange
      let store = commands(finished())
      let source = Parent(..parent(), claim: fresh())
      let assert Ok(helper) =
        recover(child().run.id, store, source, binding(), definition())

      // Act
      let actual = deliver(helper, store, fresh())

      // Assert
      actual
      |> should
      |> be_equal(Ok("answer"))
      |> or_fail_with(
        "Expected to recover a committed child after takeover and deliver its report",
      )
    }),
    it(
      "deliver the original version after a newer definition is registered",
      fn() {
        // Arrange
        let old = commands(finished())
        let assert Ok(registry) =
          create_config()
          |> add_provider(adapter())
          |> add_agent(
            binding(),
            definition: text_definition(DefinitionVersion("updated")),
          )
          |> add_historical_agent(binding(), definition: definition())
          |> validate_config
        let store = HelperStore(..old, registry:)
        let assert Ok(helper) =
          recover(child().run.id, store, parent(), binding(), definition())

        // Act
        let actual = deliver(helper, store, fresh())

        // Assert
        actual
        |> should
        |> be_equal(Ok("answer"))
        |> or_fail_with(
          "Expected to deliver the original version after a newer definition is registered",
        )
      },
    ),
    it("reject recovery for a child outside the current audience", fn() {
      // Arrange
      let store = commands(finished())

      // Act
      let actual = recover(RunId(nil), store, parent(), binding(), definition())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunId(nil), HistoryDenied("unavailable"))))
      |> or_fail_with(
        "Expected to reject recovery for a child outside the current audience",
      )
    }),
    it("check the recovered identity against the requested ID", fn() {
      // Arrange
      let item = finished()
      let store = commands(Child(..item, run: Run(..item.run, id: RunId(nil))))

      // Act
      let actual =
        recover(child().run.id, store, parent(), binding(), definition())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to check the recovered identity against the requested ID",
      )
    }),
    it("keep the report private when the commit loses ownership", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let store = commands(finished())

      // Act
      let actual = deliver(helper, store, parent().claim)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, OwnershipLost)))
      |> or_fail_with(
        "Expected to keep the report private when the commit loses ownership",
      )
    }),
    it("refuse a report with an unrelated claim", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let store = commands(finished())

      // Act
      let actual =
        deliver(helper, store, TreeClaim(..fresh(), root: RunId(nil)))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, RunChanged)))
      |> or_fail_with("Expected to refuse a report with an unrelated claim")
    }),
    it("leave an unfinished child pending", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let store = commands(child())

      // Act
      let actual = deliver(helper, store, fresh())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, OutputPending)))
      |> or_fail_with("Expected to leave an unfinished child pending")
    }),
    it("preserve cancellation without reporting a success", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let end = Cancelled("lee", "done")
      let item = child()
      let store =
        commands(Child(..item, run: Run(..item.run, status: Finished(end))))

      // Act
      let actual = deliver(helper, store, fresh())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, RunFinished(end))))
      |> or_fail_with(
        "Expected to preserve cancellation without reporting a success",
      )
    }),
    it("refuse a report with a different session order", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let item = finished()
      let store =
        commands(Child(..item, run: Run(..item.run, order: SharedOrder)))

      // Act
      let actual = deliver(helper, store, fresh())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to refuse a report with a different session order",
      )
    }),
    it("refuse a report with a different parent", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let item = finished()
      let store = commands(Child(..item, parent: RunId(max)))

      // Act
      let actual = deliver(helper, store, fresh())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, RunChanged)))
      |> or_fail_with("Expected to refuse a report with a different parent")
    }),
    it("refuse a report with a different definition", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let item = finished()
      let store =
        commands(Child(..item, run: Run(..item.run, pin: parent().run.pin)))

      // Act
      let actual = deliver(helper, store, fresh())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, RunChanged)))
      |> or_fail_with("Expected to refuse a report with a different definition")
    }),
    it("refuse a report with a lost budget", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let item = finished()
      let store =
        commands(
          Child(
            ..item,
            controls: ResolvedControls(..item.controls, inherited: []),
          ),
        )

      // Act
      let actual = deliver(helper, store, fresh())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, RunChanged)))
      |> or_fail_with("Expected to refuse a report with a lost budget")
    }),
  ])
}

fn binding() -> AgentBinding(String, String, String) {
  agent(name: "researcher")
  |> model(Model("example", "local", ModelOptions([])))
  |> create_binding(reference: create_agent_ref(namespace_url))
}

fn definition() -> Definition(String, String) {
  text_definition(DefinitionVersion("research"))
}

fn parent() -> Parent {
  let run =
    Run(
      RunId(namespace_dns),
      RunVersion(nil),
      Automatic,
      SessionId(nil),
      SharedOrder,
      Pin(create_agent_ref(nil), DefinitionVersion("writer")),
      "studio",
      Running,
      None,
      Assessment(NotAssessed, [], []),
      [],
    )
  let controls =
    ResolvedControls(
      Shape(3, 20, 10, CountExecuting),
      create_budget(RequestCap(4)),
      [HelperBudget(max, create_budget(RequestCap(3)))],
    )
  Parent(run, TreeClaim(RunId(max), nil, 1), controls)
}

fn fresh() -> TreeClaim {
  TreeClaim(RunId(max), namespace_oid, 2)
}

fn child() -> Child {
  let source = parent()
  let run =
    Run(
      ..source.run,
      id: RunId(namespace_oid),
      version: RunVersion(namespace_dns),
      session_id: SessionId(max),
      order: PerSourceOrder,
      pin: Pin(create_agent_ref(namespace_url), DefinitionVersion("research")),
    )
  Child(source.run.id, source.claim.root, run, source.controls)
}

fn finished() -> Child {
  let saved = child()
  Child(
    ..saved,
    run: Run(
      ..saved.run,
      version: RunVersion(max),
      status: Finished(Completed(TextOutput("answer"))),
    ),
  )
}

fn problem(id: RunId, reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(Some(id), None, reason))
}

fn unbound(reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, reason))
}

fn commands(snapshot: Child) -> HelperStore(Child, String) {
  let assert Ok(registry) =
    create_config()
    |> add_provider(adapter())
    |> add_agent(binding(), definition: definition())
    |> validate_config
  HelperStore(snapshot, registry, accept, read, record)
}

fn accept(
  snapshot: Child,
  source: Parent,
  request: StoredInput,
) -> Result(Child, Error(AgentError)) {
  let expected = StoredInput(child().run.pin, "\"question\"")
  case source == parent(), request == expected {
    True, True -> Ok(snapshot)
    _, _ -> Error(problem(source.run.id, OwnershipLost))
  }
}

fn read(snapshot: Child, id: RunId) -> Result(Child, Error(AgentError)) {
  case id == child().run.id {
    True -> Ok(snapshot)
    False -> Error(problem(id, HistoryDenied("unavailable")))
  }
}

fn record(
  snapshot: Child,
  claim: TreeClaim,
  value: Child,
) -> Result(Nil, Error(AgentError)) {
  case claim == fresh(), snapshot == value, value == finished() {
    True, True, True -> Ok(Nil)
    _, _, _ -> Error(problem(value.run.id, OwnershipLost))
  }
}
