//// Verify stable workflow keys, authorized replay and partial group recovery.

import dream_access.{create_agent_ref}
import dream_agent/agent.{type AgentBinding, agent, create_binding, model}
import dream_agent/config.{
  type Definition, type Pin, Pin, StoredInput, StoredOutput, add_agent,
  add_provider, create_config, validate_config,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{ReaderId, Run, RunAudience, SharedOrder}
import dream_agent/failure.{
  type WorkflowFailure, WorkflowChanged, WorkflowIncomplete,
  WorkflowResultMissing, WorkflowUnavailable,
}
import dream_agent/goal.{Assessment, NotAssessed}
import dream_agent/identity.{
  type RunId, DefinitionVersion, RunId, RunVersion, SessionId,
}
import dream_agent/limit.{
  CountExecuting, RequestCap, ResolvedControls, Shape, create_budget,
}
import dream_agent/outcome.{
  Automatic, DefinitionUnavailable, OwnershipLost, Running, WorkflowFailed,
}
import dream_agent/provider.{Model, ModelOptions}
import dream_agent/replay.{
  AccessDenied, Authorized, Available, MissingDefinition, Removed, RunClosed,
  WorkflowInvocation,
}
import dream_agent/subagent.{type Parent, Parent, TreeClaim}
import dream_agent/workflow.{
  type Invocation, type Plan, type Progress, type Report, type Snapshot,
  type StepKey, type Work, type Workflow, Begin, Continue, Parallel, Plan,
  Recorded, Report, Runner, Single, Snapshot, Started, StepKey, Unstarted,
  Workflow,
}
import dream_errors.{type Error}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_dns, namespace_oid, namespace_url, nil}
import gleam/erlang/process.{
  type Subject, new_subject, receive_forever, send, spawn,
}
import gleam/json.{string, to_string}
import gleam/list.{index_map, reverse, try_fold}
import gleam/option.{None, Some}
import gleam/result.{try}
import snippets/adapter.{adapter}
import snippets/registered.{text_definition}
import snippets/run_research.{run_research}
import snippets/run_review.{run_review}
import snippets/workflow_keys.{journal_keys}

type Fact {
  Loaded(Plan)
  Ran(Invocation)
  Saved(Invocation, Report)
  End
}

type Reply =
  Result(Nil, Error(AgentError))

pub fn tests() -> TestSuite {
  describe("Versioned workflow steps", [
    it("separate the group and sequential keys without joining strings", fn() {
      // Arrange
      let plan = single()
      let call =
        Begin(plan.step, Single, StoredInput(plan.agent, encode("draft")))

      // Act
      let actual = journal_keys(plan, call)

      // Assert
      actual
      |> should
      |> be_equal(#("[\"review\"]", "[\"review\",null]"))
      |> or_fail_with(
        "Expected the operation to separate the group and sequential keys without joining strings",
      )
    }),
    it(
      "keep a stable position key across takeover with delimiter characters in the name",
      fn() {
        // Arrange
        let plan = Plan(..group(["same", "same"]), step: step("phase,1]"))
        let call =
          Continue(
            plan.step,
            Parallel(1),
            StoredInput(plan.agent, encode("same")),
            RunId(max),
          )

        // Act
        let actual = journal_keys(plan, call)

        // Assert
        actual
        |> should
        |> be_equal(#("[\"phase,1]\"]", "[\"phase,1]\",1]"))
        |> or_fail_with(
          "Expected the operation to keep a stable position key across takeover with delimiter characters in the name",
        )
      },
    ),
    it("commit a named sequential result before returning it", fn() {
      // Arrange
      let events = new_subject()
      let child = RunId(namespace_oid)
      let plan = single()
      let call =
        Begin(plan.step, Single, StoredInput(child_pin(), encode("draft")))
      let flow =
        script(
          snapshot(plan, [Unstarted]),
          snapshot(plan, [answer(child, "answer")]),
          events,
        )

      // Act
      let actual = observe(review(flow), events)

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok("answer"), [
          Loaded(plan),
          Ran(call),
          Saved(call, report(child, "answer")),
          Loaded(plan),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to commit a named sequential result before returning it",
      )
    }),
    it(
      "recover a completed result under a different server claim without another call",
      fn() {
        // Arrange
        let before =
          replay(snapshot(single(), [answer(RunId(namespace_oid), "done")]))
        let owner =
          TreeClaim(..before.parent.claim, owner: namespace_url, generation: 2)
        let flow =
          Workflow(..before, parent: Parent(..before.parent, claim: owner))

        // Act
        let actual = review(flow)

        // Assert
        actual
        |> should
        |> be_equal(Ok("done"))
        |> or_fail_with(
          "Expected the operation to recover a completed result under a different server claim without another call",
        )
      },
    ),
    it(
      "commit overlapping equal inputs independently and return the original order",
      fn() {
        // Arrange
        let plan = group(["same", "same"])
        let input = StoredInput(child_pin(), encode("same"))
        let left = Begin(plan.step, Parallel(0), input)
        let right = Begin(plan.step, Parallel(1), input)

        // Act
        let actual = run_pair()

        // Assert
        actual
        |> should
        |> be_equal(
          #(Ok(["first", "last"]), [
            Loaded(plan),
            Saved(right, report(RunId(namespace_oid), "last")),
            Saved(left, report(RunId(nil), "first")),
            Loaded(plan),
          ]),
        )
        |> or_fail_with(
          "Expected the operation to commit overlapping equal inputs independently and return the original order",
        )
      },
    ),
    it("resume only the pending child after its sibling commits", fn() {
      // Arrange
      let events = new_subject()
      let first = answer(RunId(nil), "done")
      let child = RunId(namespace_oid)
      let before = history([first, Started(child)])
      let after = history([first, answer(child, "answer")])
      let flow = script(before, after, events)
      let plan = before.plan
      let call =
        Continue(
          plan.step,
          Parallel(1),
          StoredInput(child_pin(), encode("same")),
          child,
        )

      // Act
      let actual = observe(research(flow), events)

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(["done", "answer"]), [
          Loaded(plan),
          Ran(call),
          Saved(call, report(child, "answer")),
          Loaded(plan),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to resume only the pending child after its sibling commits",
      )
    }),
    it(
      "preserve an exact child error and its completed sibling when rebuilding",
      fn() {
        // Arrange
        let prior = answer(RunId(nil), "safe")
        let failed = Recorded(RunId(namespace_oid), Available(Error(failure())))
        let flow = replay(history([failed, prior]))

        // Act
        let actual = research(flow)

        // Assert
        actual
        |> should
        |> be_equal(Error(failure()))
        |> or_fail_with(
          "Expected the operation to preserve an exact child error and its completed sibling when rebuilding",
        )
      },
    ),
    it("record a typed child failure before passing it to the caller", fn() {
      // Arrange
      let events = new_subject()
      let plan = single()
      let child = RunId(namespace_oid)
      let reply = Report(child, Error(failure()))
      let call =
        Begin(plan.step, Single, StoredInput(child_pin(), encode("draft")))
      let base =
        script(
          snapshot(plan, [Unstarted]),
          snapshot(plan, [Recorded(child, Available(Error(failure())))]),
          events,
        )
      let flow = with_report(base, reply)

      // Act
      let actual = observe(review(flow), events)

      // Assert
      actual
      |> should
      |> be_equal(
        #(Error(failure()), [Loaded(plan), Saved(call, reply), Loaded(plan)]),
      )
      |> or_fail_with(
        "Expected the operation to record a typed child failure before passing it to the caller",
      )
    }),
    it("retain an empty parallel group without invoking the scheduler", fn() {
      // Arrange
      let flow = replay(snapshot(group([]), []))

      // Act
      let actual = run_research(flow, binding(), definition(), [])

      // Assert
      actual
      |> should
      |> be_equal(Ok([]))
      |> or_fail_with(
        "Expected the operation to retain an empty parallel group without invoking the scheduler",
      )
    }),
    it("reject a single invocation relabeled as a parallel group", fn() {
      // Arrange
      let alternate =
        Plan(..single(), inputs: [#(Parallel(0), encode("draft"))])
      let flow = replay(snapshot(alternate, [Unstarted]))

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to reject a single invocation relabeled as a parallel group",
      )
    }),
    it("refuse a changed input under a previously used key", fn() {
      // Arrange
      let original = snapshot(single(), [answer(RunId(nil), "old")])
      let flow =
        replay(
          Snapshot(
            ..original,
            plan: Plan(..single(), inputs: [#(Single, encode("changed"))]),
          ),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to refuse a changed input under a previously used key",
      )
    }),
    it("refuse a changed child version under a previously used key", fn() {
      // Arrange
      let original = snapshot(single(), [answer(RunId(nil), "old")])
      let flow =
        replay(
          Snapshot(
            ..original,
            plan: Plan(
              ..single(),
              agent: Pin(child_pin().agent, DefinitionVersion("replacement")),
            ),
          ),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to refuse a changed child version under a previously used key",
      )
    }),
    it("refuse a changed run under a previously used key", fn() {
      // Arrange
      let original = snapshot(single(), [answer(RunId(nil), "old")])
      let flow =
        replay(
          Snapshot(
            ..original,
            plan: Plan(
              ..single(),
              step: StepKey(..step("review"), run: RunId(max)),
            ),
          ),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to refuse a changed run under a previously used key",
      )
    }),
    it("refuse a changed organization under a previously used key", fn() {
      // Arrange
      let original = snapshot(single(), [answer(RunId(nil), "old")])
      let flow =
        replay(
          Snapshot(
            ..original,
            plan: Plan(
              ..single(),
              step: StepKey(..step("review"), organization: "elsewhere"),
            ),
          ),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to refuse a changed organization under a previously used key",
      )
    }),
    it("refuse a changed workflow version under a previously used key", fn() {
      // Arrange
      let original = snapshot(single(), [answer(RunId(nil), "old")])
      let flow =
        replay(
          Snapshot(
            ..original,
            plan: Plan(
              ..single(),
              step: StepKey(..step("review"), workflow: child_pin()),
            ),
          ),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to refuse a changed workflow version under a previously used key",
      )
    }),
    it("withhold a completed value after revocation", fn() {
      // Arrange
      let access = AccessDenied
      let flow =
        replay(
          Snapshot(
            ..snapshot(single(), [answer(RunId(nil), "secret")]),
            access:,
          ),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowUnavailable("review", access))))
      |> or_fail_with(
        "Expected the operation to withhold a completed value after revocation",
      )
    }),
    it("withhold a completed value after a closed workflow", fn() {
      // Arrange
      let access = RunClosed
      let flow =
        replay(
          Snapshot(
            ..snapshot(single(), [answer(RunId(nil), "secret")]),
            access:,
          ),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowUnavailable("review", access))))
      |> or_fail_with(
        "Expected the operation to withhold a completed value after a closed workflow",
      )
    }),
    it(
      "withhold a completed value after an unavailable registered definition",
      fn() {
        // Arrange
        let access = MissingDefinition
        let flow =
          replay(
            Snapshot(
              ..snapshot(single(), [answer(RunId(nil), "secret")]),
              access:,
            ),
          )

        // Act
        let actual = review(flow)

        // Assert
        actual
        |> should
        |> be_equal(Error(problem(WorkflowUnavailable("review", access))))
        |> or_fail_with(
          "Expected the operation to withhold a completed value after an unavailable registered definition",
        )
      },
    ),
    it("withhold a completed value after a different invocation key", fn() {
      // Arrange
      let access =
        Authorized(WorkflowInvocation(
          create_agent_ref(nil),
          DefinitionVersion("writer-v1"),
          "other",
        ))
      let flow =
        replay(
          Snapshot(
            ..snapshot(single(), [answer(RunId(nil), "secret")]),
            access:,
          ),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowUnavailable("review", access))))
      |> or_fail_with(
        "Expected the operation to withhold a completed value after a different invocation key",
      )
    }),
    it("verify current access again after committing the report", fn() {
      // Arrange
      let loaded =
        Snapshot(
          ..snapshot(single(), [answer(RunId(namespace_oid), "secret")]),
          access: AccessDenied,
        )
      let flow = script(snapshot(single(), [Unstarted]), loaded, new_subject())

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowUnavailable("review", AccessDenied))))
      |> or_fail_with(
        "Expected the operation to verify current access again after committing the report",
      )
    }),
    it("keep removal terminal without dispatching another child", fn() {
      // Arrange
      let flow = replay(snapshot(single(), [Recorded(RunId(nil), Removed)]))

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowResultMissing("review"))))
      |> or_fail_with(
        "Expected the operation to keep removal terminal without dispatching another child",
      )
    }),
    it("refuse incomplete history before starting any children", fn() {
      // Arrange
      let flow = replay(history([Unstarted]))

      // Act
      let actual = research(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("research"))))
      |> or_fail_with(
        "Expected the operation to refuse incomplete history before starting any children",
      )
    }),
    it("refuse a repeated child identity before invoking any workers", fn() {
      // Arrange
      let flow =
        replay(history([Started(RunId(nil)), answer(RunId(nil), "done")]))

      // Act
      let actual = research(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("research"))))
      |> or_fail_with(
        "Expected the operation to refuse a repeated child identity before invoking any workers",
      )
    }),
    it("refuse the parent as its own child", fn() {
      // Arrange
      let flow = replay(snapshot(single(), [Started(parent().run.id)]))

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to refuse the parent as its own child",
      )
    }),
    it("reject a different child supplied for an existing admission", fn() {
      // Arrange
      let flow =
        script(
          snapshot(single(), [Started(RunId(nil))]),
          snapshot(single(), [Unstarted]),
          new_subject(),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to reject a different child supplied for an existing admission",
      )
    }),
    it("reject a report that names the parent instead of the child", fn() {
      // Arrange
      let flow = with_report(ready(), report(parent().run.id, "bad"))

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to reject a report that names the parent instead of the child",
      )
    }),
    it("reject another definition on a fresh report", fn() {
      // Arrange
      let flow =
        with_report(
          ready(),
          Report(RunId(nil), Ok(StoredOutput(parent().run.pin, encode("bad")))),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to reject another definition on a fresh report",
      )
    }),
    it("reject a committed result recorded under a replaced child", fn() {
      // Arrange
      let child = RunId(namespace_oid)
      let flow =
        script(
          snapshot(single(), [Started(child)]),
          snapshot(single(), [answer(RunId(nil), "bad")]),
          new_subject(),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("review"))))
      |> or_fail_with(
        "Expected the operation to reject a committed result recorded under a replaced child",
      )
    }),
    it("detect a changed receipt when joining a sibling", fn() {
      // Arrange
      let before = history([answer(RunId(nil), "one"), Unstarted])
      let after =
        history([
          answer(RunId(nil), "changed"),
          answer(RunId(namespace_oid), "answer"),
        ])
      let flow = script(before, after, new_subject())

      // Act
      let actual = research(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowChanged("research"))))
      |> or_fail_with(
        "Expected the operation to detect a changed receipt when joining a sibling",
      )
    }),
    it("require a durable result before reporting completion", fn() {
      // Arrange
      let flow =
        script(
          snapshot(single(), [Unstarted]),
          snapshot(single(), [Started(RunId(namespace_oid))]),
          new_subject(),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(WorkflowIncomplete("review"))))
      |> or_fail_with(
        "Expected the operation to require a durable result before reporting completion",
      )
    }),
    it("return a journal write error without issuing the call again", fn() {
      // Arrange
      let original = ready()
      let flow =
        Workflow(
          ..original,
          runner: Runner(..original.runner, save: fn(_, _, _) {
            Error(failure())
          }),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(failure()))
      |> or_fail_with(
        "Expected the operation to return a journal write error without issuing the call again",
      )
    }),
    it("return a runner failure without recording a fabricated result", fn() {
      // Arrange
      let base = ready()
      let flow =
        Workflow(
          ..base,
          runner: Runner(fn(_, _) { Error(failure()) }, fn(_, _, _) {
            panic as "unconfirmed report"
          }),
        )

      // Act
      let actual = review(flow)

      // Assert
      actual
      |> should
      |> be_equal(Error(failure()))
      |> or_fail_with(
        "Expected the operation to return a runner failure without recording a fabricated result",
      )
    }),
    it(
      "require the exact historical registration before reading the step",
      fn() {
        // Arrange
        let flow =
          Workflow(..ready(), load: fn(_, _) {
            panic as "read with incompatible definition"
          })
        let changed = text_definition(DefinitionVersion("missing"))

        // Act
        let actual = run_review(flow, binding(), changed, "draft")

        // Assert
        actual
        |> should
        |> be_equal(
          Error(
            agent_error_to_dream_error(AgentError(
              None,
              None,
              DefinitionUnavailable,
            )),
          ),
        )
        |> or_fail_with(
          "Expected the operation to require the exact historical registration before reading the step",
        )
      },
    ),
    it("require a known agent before evaluating the input codec", fn() {
      // Arrange
      let flow =
        Workflow(..ready(), load: fn(_, _) { panic as "unregistered read" })
      let other =
        agent(name: "missing")
        |> create_binding(reference: create_agent_ref(max))

      // Act
      let actual = run_review(flow, other, definition(), "draft")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            None,
            DefinitionUnavailable,
          )),
        ),
      )
      |> or_fail_with(
        "Expected the operation to require a known agent before evaluating the input codec",
      )
    }),
  ])
}

fn binding() -> AgentBinding(String, String, String) {
  agent(name: "researcher")
  |> model(Model("example", "local", ModelOptions([])))
  |> create_binding(reference: create_agent_ref(namespace_url))
}

fn child_pin() -> Pin {
  Pin(create_agent_ref(namespace_url), DefinitionVersion("research-v1"))
}

fn definition() -> Definition(String, String) {
  text_definition(child_pin().version)
}

fn parent() -> Parent {
  let run =
    Run(
      RunId(namespace_dns),
      RunVersion(nil),
      Automatic,
      SessionId(nil),
      SharedOrder,
      Pin(create_agent_ref(nil), DefinitionVersion("writer-v1")),
      "studio",
      Running,
      None,
      Assessment(NotAssessed, [], []),
      [],
      RunAudience(ReaderId("studio", "lee"), []),
    )
  let controls =
    ResolvedControls(
      Shape(3, 20, 10, CountExecuting),
      create_budget(RequestCap(4)),
      [],
    )
  Parent(run, TreeClaim(RunId(max), nil, 1), controls)
}

fn step(key: String) -> StepKey {
  let run = parent().run
  StepKey(run.organization, run.id, run.pin, key)
}

fn single() -> Plan {
  Plan(step("review"), child_pin(), [#(Single, encode("draft"))])
}

fn group(values: List(String)) -> Plan {
  Plan(
    step("research"),
    child_pin(),
    index_map(values, fn(value, index) { #(Parallel(index), encode(value)) }),
  )
}

fn encode(value: String) -> String {
  to_string(string(value))
}

fn snapshot(plan: Plan, progress: List(Progress)) -> Snapshot {
  let pin = plan.step.workflow
  Snapshot(
    plan,
    Authorized(WorkflowInvocation(pin.agent, pin.version, plan.step.key)),
    progress,
  )
}

fn answer(id: RunId, value: String) -> Progress {
  Recorded(id, Available(Ok(StoredOutput(child_pin(), encode(value)))))
}

fn report(child: RunId, body: String) -> Report {
  Report(child, Ok(StoredOutput(child_pin(), encode(body))))
}

fn failure() -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(
    Some(RunId(namespace_oid)),
    Some("researcher"),
    OwnershipLost,
  ))
}

fn problem(cause: WorkflowFailure) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(
    Some(parent().run.id),
    None,
    WorkflowFailed(cause),
  ))
}

fn script(
  first: Snapshot,
  last: Snapshot,
  events: Subject(Fact),
) -> Workflow(String) {
  let queue = new_subject()
  send(queue, first)
  send(queue, last)
  let assert Ok(registry) =
    create_config()
    |> add_provider(adapter())
    |> add_agent(binding(), definition: definition())
    |> validate_config
  Workflow(
    parent(),
    registry,
    fn(_, plan) {
      send(events, Loaded(plan))
      Ok(receive_forever(queue))
    },
    Runner(
      fn(_, call) {
        send(events, Ran(call))
        Ok(report(RunId(namespace_oid), "answer"))
      },
      fn(_, call, reply) {
        send(events, Saved(call, reply))
        Ok(Nil)
      },
    ),
    drive,
  )
}

fn drive(jobs: List(Work), run: fn(Work) -> Reply) -> Reply {
  try_fold(jobs, Nil, fn(_, job) { run(job) })
}

fn review(flow: Workflow(String)) -> Result(String, Error(AgentError)) {
  run_review(flow, binding(), definition(), "draft")
}

fn research(flow: Workflow(String)) -> Result(List(String), Error(AgentError)) {
  run_research(flow, binding(), definition(), ["same", "same"])
}

fn history(values: List(Progress)) -> Snapshot {
  snapshot(group(["same", "same"]), values)
}

fn collect(events: Subject(Fact), facts: List(Fact)) -> List(Fact) {
  case receive_forever(events) {
    End -> reverse(facts)
    next -> collect(events, [next, ..facts])
  }
}

fn observe(result: value, events: Subject(Fact)) -> #(value, List(Fact)) {
  send(events, End)
  #(result, collect(events, []))
}

fn forbidden(
  _parent: Parent,
  _call: Invocation,
) -> Result(Report, Error(AgentError)) {
  panic as "Attempted to start a completed or unauthorized step"
}

fn replay(snapshot: Snapshot) -> Workflow(String) {
  let flow = script(snapshot, snapshot, new_subject())
  Workflow(..flow, runner: Runner(..flow.runner, run: forbidden))
}

fn with_report(flow: Workflow(String), answer: Report) -> Workflow(String) {
  Workflow(..flow, runner: Runner(..flow.runner, run: fn(_, _) { Ok(answer) }))
}

fn ready() -> Workflow(String) {
  script(
    snapshot(single(), [Unstarted]),
    snapshot(single(), [answer(RunId(namespace_oid), "answer")]),
    new_subject(),
  )
}

fn run_pair() -> #(Result(List(String), Error(AgentError)), List(Fact)) {
  let events = new_subject()
  let gates = new_subject()
  let completed = new_subject()
  let first = history([Unstarted, Unstarted])
  let last =
    history([answer(RunId(nil), "first"), answer(RunId(namespace_oid), "last")])
  let base = script(first, last, events)
  let runner =
    Runner(
      fn(_, call) {
        let gate = new_subject()
        send(gates, #(call.position, gate))
        Ok(receive_forever(gate))
      },
      base.runner.save,
    )
  let schedule = fn(jobs: List(Work), run: fn(Work) -> Reply) {
    let assert [left, right] = jobs
    let _left = spawn(fn() { send(completed, run(left)) })
    let _right = spawn(fn() { send(completed, run(right)) })
    let first_gate = receive_forever(gates)
    let second_gate = receive_forever(gates)
    let assert #(#(Parallel(0), a), #(Parallel(1), b)) = case first_gate.0 {
      Parallel(0) -> #(first_gate, second_gate)
      _ -> #(second_gate, first_gate)
    }
    send(b, report(RunId(namespace_oid), "last"))
    use Nil <- try(receive_forever(completed))
    send(a, report(RunId(nil), "first"))
    receive_forever(completed)
  }
  observe(research(Workflow(..base, runner:, schedule:)), events)
}
