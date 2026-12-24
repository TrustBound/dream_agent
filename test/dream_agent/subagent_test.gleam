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
import dream_agent/execution.{
  PerSourceOrder, ReaderId, Run, RunAudience, SharedOrder,
}
import dream_agent/goal.{Assessment, NotAssessed}
import dream_agent/identity.{
  type RunId, DefinitionVersion, RunId, RunVersion, SessionId,
}
import dream_agent/limit.{
  AgentLimit, CountExecuting, HelperBudget, RequestCap, ResolvedControls, Shape,
  create_budget,
}
import dream_agent/outcome.{
  type Driver, type Reason, Automatic, Cancelled, Completed,
  DefinitionUnavailable, Finished, HistoryDenied, LimitReached, Manual,
  OutputPending, OwnershipLost, Ready, RunChanged, RunFinished, Running,
  TextOutput, UnknownAgent, Waiting, WaitingForAgent,
}
import dream_agent/provider.{Model, ModelOptions}
import dream_agent/subagent.{
  type BackgroundStore, type Child, type HelperStore, type Parent, type Parking,
  type ReportReceipt, type TreeClaim, BackgroundStore, Child, Delivery,
  HelperStore, KeepRunning, Parent, Parked, ReportReceipt, ReportTrigger,
  TreeClaim, get_child, start_helper,
}
import dream_errors.{type Error}
import dream_uuid.{max, namespace_dns, namespace_oid, namespace_url, nil}
import gleam/option.{type Option, None, Some}
import gleam/result.{map}
import snippets/adapter.{adapter}
import snippets/background_reports.{park_if_idle, take_report}
import snippets/helper_journal.{ask_helper, deliver, recover}
import snippets/registered.{text_definition}

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}

pub fn tests() -> TestSuite {
  describe("Helper journals", [
    it("reject a child that drops an inherited reader", fn() {
      // Arrange
      let incomplete =
        Run(..child().run, audience: RunAudience(ReaderId("studio", "lee"), []))
      let store = commands(Child(..child(), run: incomplete))

      // Act
      let actual =
        start_helper(
          parent(),
          store,
          agent: binding(),
          definition: definition(),
          input: "question",
        )
        |> map(get_child)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject a child that drops an inherited reader",
      )
    }),
    it("reject a report that loses a reader after delegation", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let incomplete =
        Run(
          ..finished().run,
          audience: RunAudience(ReaderId("studio", "lee"), []),
        )
      let store = commands(Child(..finished(), run: incomplete))

      // Act
      let actual = deliver(helper, store, fresh())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject a report that loses a reader after delegation",
      )
    }),
    it("leave a busy parent running if a report beat the wait", fn() {
      // Arrange
      let store = background(KeepRunning, None)

      // Act
      let actual = park_if_idle(parent(), store)

      // Assert
      actual
      |> should
      |> be_equal(Ok(parent()))
      |> or_fail_with(
        "Expected to leave a busy parent running if a report beat the wait",
      )
    }),
    it("keep the outstanding children in their spawn order", fn() {
      // Arrange
      let store =
        background(
          Parked(RunVersion(namespace_url), child().run.id, [
            RunId(namespace_url),
          ]),
          None,
        )

      // Act
      let actual = park_if_idle(parent(), store)

      // Assert
      actual
      |> should
      |> be_equal(Ok(parked(Automatic)))
      |> or_fail_with(
        "Expected to keep the outstanding children in their spawn order",
      )
    }),
    it("reject a parked parent without a new version", fn() {
      // Arrange
      let store =
        background(Parked(parent().run.version, child().run.id, []), None)

      // Act
      let actual = park_if_idle(parent(), store)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to reject a parked parent without a new version",
      )
    }),
    it("reject the tree root substituted for a pending child", fn() {
      // Arrange
      let store =
        background(
          Parked(RunVersion(max), child().run.id, [parent().claim.root]),
          None,
        )

      // Act
      let actual = park_if_idle(parent(), store)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to reject the tree root substituted for a pending child",
      )
    }),
    it("preserve a lost claim when parking", fn() {
      // Arrange
      let current = background(KeepRunning, None)
      let store =
        BackgroundStore(..current, park: fn(_, _) {
          Error(problem(parent().run.id, OwnershipLost))
        })

      // Act
      let actual = park_if_idle(parent(), store)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, OwnershipLost)))
      |> or_fail_with("Expected to preserve a lost claim when parking")
    }),
    it("resume an automatic parent with the original report identity", fn() {
      // Arrange
      let current = parked(Automatic)
      let store = background(KeepRunning, Some(receipt()))
      let expected =
        Parent(
          ..current,
          run: Run(..current.run, version: RunVersion(max), status: Running),
        )

      // Act
      let actual = take_report(current, store, ReportTrigger(namespace_oid))

      // Assert
      actual
      |> should
      |> be_equal(Ok(Some(Delivery(expected, child().run.id, 2))))
      |> or_fail_with(
        "Expected to resume an automatic parent with the original report identity",
      )
    }),
    it("make a manual report available without driving another step", fn() {
      // Arrange
      let current = parked(Manual)
      let store = background(KeepRunning, Some(receipt()))
      let expected =
        Parent(
          ..current,
          run: Run(..current.run, version: RunVersion(max), status: Ready),
        )

      // Act
      let actual = take_report(current, store, ReportTrigger(namespace_oid))

      // Assert
      actual
      |> should
      |> be_equal(Ok(Some(Delivery(expected, child().run.id, 2))))
      |> or_fail_with(
        "Expected to make a manual report available without driving another step",
      )
    }),
    it("deliver to a still running parent without changing the driver", fn() {
      // Arrange
      let current = parent()
      let store = background(KeepRunning, Some(receipt()))
      let expected =
        Parent(
          ..current,
          run: Run(..current.run, version: RunVersion(max), status: Running),
        )

      // Act
      let actual = take_report(current, store, ReportTrigger(namespace_oid))

      // Assert
      actual
      |> should
      |> be_equal(Ok(Some(Delivery(expected, child().run.id, 2))))
      |> or_fail_with(
        "Expected to deliver to a still running parent without changing the driver",
      )
    }),
    it("leave an already consumed wake-up alone", fn() {
      // Arrange
      let current = parked(Automatic)
      let store = background(KeepRunning, None)

      // Act
      let actual = take_report(current, store, ReportTrigger(namespace_oid))

      // Assert
      actual
      |> should
      |> be_equal(Ok(None))
      |> or_fail_with("Expected to leave an already consumed wake-up alone")
    }),
    it("propagate a lost claim when taking a report", fn() {
      // Arrange
      let current = parked(Automatic)
      let store = background(KeepRunning, Some(receipt()))

      // Act
      let actual = take_report(current, store, ReportTrigger(nil))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, OwnershipLost)))
      |> or_fail_with("Expected to propagate a lost claim when taking a report")
    }),
    it("reject a child claiming to be its own parent", fn() {
      // Arrange
      let current = parked(Automatic)
      let store =
        background(
          KeepRunning,
          Some(ReportReceipt(..receipt(), child: current.run.id)),
        )

      // Act
      let actual = take_report(current, store, ReportTrigger(namespace_oid))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to reject a child claiming to be its own parent",
      )
    }),
    it("reject a response reusing the parked version", fn() {
      // Arrange
      let current = parked(Automatic)
      let store =
        background(
          KeepRunning,
          Some(ReportReceipt(..receipt(), version: current.run.version)),
        )

      // Act
      let actual = take_report(current, store, ReportTrigger(namespace_oid))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to reject a response reusing the parked version",
      )
    }),
    it("preserve cancellation after a late report", fn() {
      // Arrange
      let end = Cancelled("lee", "done")
      let current =
        Parent(..parent(), run: Run(..parent().run, status: Finished(end)))
      let store = background(KeepRunning, Some(receipt()))

      // Act
      let actual = take_report(current, store, ReportTrigger(namespace_oid))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunFinished(end))))
      |> or_fail_with("Expected to preserve cancellation after a late report")
    }),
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
      RunAudience(ReaderId("studio", "lee"), [ReaderId("studio", "sam")]),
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

fn parked(driver: Driver) -> Parent {
  let waiting =
    Waiting([
      WaitingForAgent(child().run.id),
      WaitingForAgent(RunId(namespace_url)),
    ])
  Parent(
    ..parent(),
    run: Run(
      ..parent().run,
      driver:,
      version: RunVersion(namespace_url),
      status: waiting,
    ),
  )
}

fn receipt() -> ReportReceipt {
  ReportReceipt(child().run.id, 2, RunVersion(max))
}

fn background(
  parking: Parking,
  report: Option(ReportReceipt),
) -> BackgroundStore(#(Parking, Option(ReportReceipt))) {
  BackgroundStore(
    store: #(parking, report),
    park: fn(pair, _) { Ok(pair.0) },
    consume: fn(pair, _, trigger) {
      case trigger == ReportTrigger(namespace_oid) {
        True -> Ok(pair.1)
        False -> Error(problem(parent().run.id, OwnershipLost))
      }
    },
  )
}
