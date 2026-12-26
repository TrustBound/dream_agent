//// Drive real proposals through the typed step interface with controlled
//// releases. The fixture never needs a provider, a wall clock or a network.

import dream_access.{
  Actor, Allow, AnsweredBy, Ask, Deny, ForPerson, Principal, anyone,
}
import dream_agent/action.{ActionRef, ActionRevision, AttemptId}
import dream_agent/agent.{add_tool, agent, model}
import dream_agent/batch.{
  type Controls, Answered, Controls, Deferred, NeedsReview, NotDispatched,
  Observation, OutcomeUnknown, Refused, Stored, Unconfirmed, WorkerStopped,
}
import dream_agent/error.{AgentError, agent_error_to_dream_error}
import dream_agent/failure.{InvalidReadCapacity}
import dream_agent/identity.{RunId}
import dream_agent/message.{type AssistantPart, ToolUse}
import dream_agent/outcome.{
  ConfigInvalid, OwnershipLost, ToolBindingMismatch, ToolRunnerFailed,
}
import dream_agent/provider.{ModelResponse, ToolUseRequested}
import dream_agent/schema.{string_schema}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolFailure, type ToolOutput, Rejected,
  Returned, ToolCall, ToolFailure, set_memory, set_read_only, text_output, tool,
}
import dream_agent/turn.{
  type StepRequest, type ToolBatch, type ToolBatchResult, type ToolProposal,
  NeedModel, NeedTools, ToolProposal, apply_reply, create_reply, create_state,
  get_plan,
}
import dream_agent/usage.{Usage}
import dream_agent/worker.{
  HeapWords, WorkerKilled, WorkerPolicy, create_memory_budget,
}
import dream_errors.{get_cause}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}

import dream_uuid.{max, namespace_dns, namespace_oid, namespace_url, nil, v5}
import gleam/erlang/process.{
  type Pid, type Subject, Killed, ProcessDown, kill, monitor, new_selector,
  new_subject, receive_forever, select_specific_monitor, select_trapped_exits,
  selector_receive_forever, self, send, spawn, spawn_unlinked, subject_owner,
  trap_exits,
}
import gleam/function.{identity}
import gleam/json.{int, string}
import gleam/list.{reverse, sort}
import gleam/option.{type Option, None, Some}
import gleam/string.{compare}
import snippets/echo_tool.{echo_tool}
import snippets/prepared_tool.{prepared_tool}
import snippets/scripted_model.{scripted_model}
import snippets/tool_batch.{tool_batch}

type Trace {
  Admit(id: String)
  Invoked(id: String)
  Committed(id: String)
  End
}

type Service {
  Service(
    trace: Subject(Trace),
    gates: Option(Subject(#(String, Subject(Nil)))),
  )
}

pub fn tests() -> TestSuite {
  describe("Protected tool batches", [
    it("apply a read override and the harness budget on a write", fn() {
      // Arrange
      let parts = [read("read-budget"), write("write-budget")]
      // Act
      let #(actual, _) = run(parts, 1)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok([success("read", "read-budget"), success("write", "write-budget")]),
      )
      |> or_fail_with("Expected both worker flags to match")
    }),
    it("keep a worker crash distinct from a kill", fn() {
      // Arrange
      let parts = [write("exception")]
      // Act
      let assert #(
        Ok([Stored(Observation(_, Some(actual), OutcomeUnknown(_)))]),
        _,
      ) = run(parts, 1)
      // Assert
      actual
      |> should
      |> be_equal(call("exception"))
      |> or_fail_with("Expected the uncertain original call")
    }),
    it("use the prepared typed input after admitting a custom invocation", fn() {
      // Act
      let actual =
        prepared_tool(
          echo_tool(),
          fn() { Ok(call("a")) },
          "Hello",
          arguments: "\"Lee\"",
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(Returned(text_output("Hello Lee"))))
      |> or_fail_with(
        "Expected the operation to use the prepared typed input after admitting a custom invocation",
      )
    }),
    it("reject zero read capacity before any tool starts", fn() {
      // Act
      let actual = run([write("a"), read("b")], 0)

      // Assert
      actual
      |> should
      |> be_equal(#(Error(problem(ConfigInvalid(InvalidReadCapacity(0)))), []))
      |> or_fail_with(
        "Expected the operation to reject zero read capacity before any tool starts",
      )
    }),
    it("reject negative read capacity before any tool starts", fn() {
      // Act
      let actual = run([write("a"), read("b")], -1)

      // Assert
      actual
      |> should
      |> be_equal(#(Error(problem(ConfigInvalid(InvalidReadCapacity(-1)))), []))
      |> or_fail_with(
        "Expected the operation to reject negative read capacity before any tool starts",
      )
    }),
    it("run writes alone in model order", fn() {
      // Act
      let actual = run([write("a"), write("b")], 2)

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok([success("write", "a"), success("write", "b")]), [
          Admit("a"),
          Invoked("a"),
          Committed("a"),
          Admit("b"),
          Invoked("b"),
          Committed("b"),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to run writes alone in model order",
      )
    }),
    it(
      "finish reads before a write and preserve its position before later reads",
      fn() {
        // Act
        let actual = run([read("a"), write("b"), read("c")], 2)

        // Assert
        actual
        |> should
        |> be_equal(
          #(
            Ok([
              success("read", "a"),
              success("write", "b"),
              success("read", "c"),
            ]),
            [
              Admit("a"),
              Invoked("a"),
              Committed("a"),
              Admit("b"),
              Invoked("b"),
              Committed("b"),
              Admit("c"),
              Invoked("c"),
              Committed("c"),
            ],
          ),
        )
        |> or_fail_with(
          "Expected the operation to finish reads before a write and preserve its position before later reads",
        )
      },
    ),
    it(
      "refill a free slot while another read remains blocked and return proposal order",
      fn() {
        // Act
        let actual = parallel_reads()

        // Assert
        actual
        |> should
        |> be_equal(#(
          ["a", "b"],
          "c",
          Ok([success("read", "a"), success("read", "b"), success("read", "c")]),
        ))
        |> or_fail_with(
          "Expected the operation to refill a free slot while another read remains blocked and return proposal order",
        )
      },
    ),
    it("store a denial without calling the handler", fn() {
      // Act
      let actual = run([write("denied")], 1)

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok([saved("write", "denied", Refused("denied"))]), [
          Admit("denied"),
          Committed("denied"),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to store a denial without calling the handler",
      )
    }),
    it("leave a review pending without calling the handler", fn() {
      // Act
      let actual = run([write("ask")], 1)

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok([saved("write", "ask", NeedsReview(AnsweredBy(anyone())))]), [
          Admit("ask"),
          Committed("ask"),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to leave a review pending without calling the handler",
      )
    }),
    it("keep an admission failure before a tool write", fn() {
      // Act
      let actual = run([write("revoked")], 1)

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Ok([saved("write", "revoked", NotDispatched(problem(OwnershipLost)))]),
          [Admit("revoked"), Committed("revoked")],
        ),
      )
      |> or_fail_with(
        "Expected the operation to keep an admission failure before a tool write",
      )
    }),
    it("preserve a typed tool failure", fn() {
      // Act
      let actual = run([read("failed")], 1)

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Ok([
            saved("read", "failed", Answered(Rejected(ToolFailure("failed")))),
          ]),
          [Admit("failed"), Invoked("failed"), Committed("failed")],
        ),
      )
      |> or_fail_with("Expected the operation to preserve a typed tool failure")
    }),
    it(
      "keep the interrupted attempt uncertain and retain the next independent result",
      fn() {
        // Act
        let actual = interrupted()

        // Assert
        actual
        |> should
        |> be_equal(
          #(call("lost"), success("write", "after"), [
            Admit("lost"),
            Invoked("lost"),
            Committed("lost"),
            Admit("after"),
            Invoked("after"),
            Committed("after"),
          ]),
        )
        |> or_fail_with(
          "Expected the operation to keep the interrupted attempt uncertain and retain the next independent result",
        )
      },
    ),
    it("preserve an unconfirmed observation and defer an unstarted write", fn() {
      // Arrange
      let assert Stored(observation) = success("write", "unstored")

      // Act
      let actual = run([write("unstored"), write("later")], 1)

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Ok([
            Unconfirmed(observation, problem(OwnershipLost)),
            Deferred(proposal("write", "later")),
          ]),
          [Admit("unstored"), Invoked("unstored"), Committed("unstored")],
        ),
      )
      |> or_fail_with(
        "Expected the operation to preserve an unconfirmed observation and defer an unstarted write",
      )
    }),
    it("keep active results when storing one read fails", fn() {
      // Arrange
      let assert Stored(observation) = success("read", "unstored")

      // Act
      let actual = held_reads()

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Ok([
            Unconfirmed(observation, problem(OwnershipLost)),
            success("read", "other"),
            Deferred(proposal("write", "later")),
          ]),
          ["other", "unstored"],
        ),
      )
      |> or_fail_with(
        "Expected the operation to keep active results when storing one read fails",
      )
    }),
    it("validate malformed input before deciding or dispatching", fn() {
      // Act
      let actual = invalid_input()

      // Assert
      actual
      |> should
      |> be_equal(#(ToolProposal("bad", "write", int(7)), [Committed("bad")]))
      |> or_fail_with(
        "Expected the operation to validate malformed input before deciding or dispatching",
      )
    }),
    it("reject the wrong tool before admission", fn() {
      // Act
      let actual = run([ToolUse("mismatch", "mismatch", string("mismatch"))], 1)

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Ok([
            Stored(Observation(
              proposal("mismatch", "mismatch"),
              None,
              NotDispatched(problem(ToolBindingMismatch)),
            )),
          ]),
          [Committed("mismatch")],
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject the wrong tool before admission",
      )
    }),
    it("reject an undeclared handler before admission", fn() {
      // Act
      let actual = run([ToolUse("hidden", "hidden", string("hidden"))], 1)

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Ok([
            Stored(Observation(
              proposal("hidden", "hidden"),
              None,
              NotDispatched(problem(ToolBindingMismatch)),
            )),
          ]),
          [Committed("hidden")],
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject an undeclared handler before admission",
      )
    }),
    it("reject a foreign run before admission", fn() {
      // Act
      let actual = run([ToolUse("foreign", "write", string("foreign"))], 1)

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Ok([
            Stored(Observation(
              proposal("write", "foreign"),
              None,
              NotDispatched(problem(ToolBindingMismatch)),
            )),
          ]),
          [Committed("foreign")],
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject a foreign run before admission",
      )
    }),
    it("reject a swapped call reference before admission", fn() {
      // Act
      let actual = run([ToolUse("swapped", "write", string("swapped"))], 1)

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Ok([
            Stored(Observation(
              proposal("write", "swapped"),
              None,
              NotDispatched(problem(ToolBindingMismatch)),
            )),
          ]),
          [Committed("swapped")],
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject a swapped call reference before admission",
      )
    }),
    it("preserve a rejected lookup without an invocation", fn() {
      // Act
      let actual = run([ToolUse("unknown", "unknown", string("unknown"))], 1)

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Ok([
            Stored(Observation(
              proposal("unknown", "unknown"),
              None,
              NotDispatched(problem(OwnershipLost)),
            )),
          ]),
          [Committed("unknown")],
        ),
      )
      |> or_fail_with(
        "Expected the operation to preserve a rejected lookup without an invocation",
      )
    }),
    it(
      "start no queued write after losing the caller during a journal commit",
      fn() {
        // Act
        let actual = count_after_exit()

        // Assert
        actual
        |> should
        |> be_equal(0)
        |> or_fail_with(
          "Expected the next write to stay queued after caller loss",
        )
      },
    ),
    it("stop a tool that traps exits when its caller disappears", fn() {
      // Act
      let actual = stop_trapping_worker()
      // Assert
      actual
      |> should
      |> be_equal(Killed)
      |> or_fail_with(
        "Expected caller loss to stop a worker even when it handles linked exits",
      )
    }),
    it(
      "stop a trapping sibling after caller loss during a journal commit",
      fn() {
        // Act
        let actual = stop_after_commit()
        // Assert
        actual
        |> should
        |> be_equal(Killed)
        |> or_fail_with(
          "Expected active reads to stop before another worker starts",
        )
      },
    ),
    it("stop an active worker when its batch caller exits", fn() {
      // Act
      let actual = stop_owner()

      // Assert
      actual
      |> should
      |> be_equal(Ok(Nil))
      |> or_fail_with(
        "Expected the operation to stop an active worker when its batch caller exits",
      )
    }),
    it("return a typed runner failure on loss of the journal coordinator", fn() {
      // Act
      let actual = failed_store()

      // Assert
      actual
      |> should
      |> be_equal(RunId(nil))
      |> or_fail_with(
        "Expected the operation to return a typed runner failure on loss of the journal coordinator",
      )
    }),
  ])
}

fn read(id: String) {
  ToolUse(id, "read", string(id))
}

fn write(id: String) {
  ToolUse(id, "write", string(id))
}

fn problem(reason) {
  agent_error_to_dream_error(AgentError(Some(RunId(nil)), None, reason))
}

fn call(id: String) -> ToolCall {
  ToolCall(
    RunId(nil),
    id,
    ActionRef(v5(namespace_url, id)),
    ActionRevision(v5(namespace_dns, id)),
    AttemptId(v5(namespace_oid, id)),
    Actor(ForPerson(Principal("sam", "red", [])), []),
    None,
    "helper",
  )
}

fn proposal(name: String, id: String) {
  ToolProposal(id, name, string(id))
}

fn saved(name: String, id: String, disposition) {
  Stored(Observation(proposal(name, id), Some(call(id)), disposition))
}

fn success(name: String, id: String) {
  saved(name, id, Answered(Returned(text_output(id))))
}

fn operation(name: String) -> Tool(Service) {
  tool(name:, description: "Fixture", input: string_schema(), run: invoke)
}

fn batch(
  parts: List(AssistantPart),
) -> StepRequest(ToolBatch, ToolBatchResult) {
  let definition =
    agent(name: "helper")
    |> model(scripted_model())
    |> add_tool(set_read_only(operation("read")))
    |> add_tool(operation("write"))
  let state = create_state(definition, input: "tools", reference: "work")
  let assert Ok(NeedModel(first)) = get_plan(state)
  let response =
    ModelResponse(
      "step",
      parts,
      ToolUseRequested,
      Usage(1, 1, 0, 0, 1, 0),
      None,
      None,
    )
  let assert Ok(next) =
    apply_reply(state, create_reply(first, result: Ok(response)))
  let assert Ok(NeedTools(work)) = get_plan(next)
  work
}

fn resolve(name: String) {
  case name {
    "unknown" -> Error(problem(OwnershipLost))
    "read" -> get_read_tool(name)
    "mismatch" -> Ok(operation("write"))
    _ -> Ok(operation(name))
  }
}

fn bind(proposed: ToolProposal, _contract) {
  case proposed.call_id {
    "foreign" -> Ok(ToolCall(..call("foreign"), run_id: RunId(max)))
    "swapped" -> Ok(call("other"))
    id -> Ok(call(id))
  }
}

fn controls(trace: Subject(Trace)) -> Controls(Service) {
  let assert Some(budget) = create_memory_budget(HeapWords(100_000))
  Controls(
    RunId(nil),
    WorkerPolicy(budget, None),
    resolve,
    bind,
    fn(_, bound, _) { admit(bound.call_id, trace) },
    fn(entry) { store(entry.proposal.call_id, trace) },
  )
}

fn admit(id: String, trace: Subject(Trace)) {
  send(trace, Admit(id))
  verdict(id)
}

fn verdict(id: String) {
  case id {
    "denied" -> Ok(Deny("denied"))
    "ask" -> Ok(Ask(AnsweredBy(anyone())))
    "revoked" -> Error(problem(OwnershipLost))
    _ -> Ok(Allow)
  }
}

fn store(id: String, trace: Subject(Trace)) {
  send(trace, Committed(id))
  settlement(id)
}

fn settlement(id: String) {
  case id {
    "unstored" -> Error(problem(OwnershipLost))
    "crash" -> stop_task(problem(OwnershipLost))
    _ -> Ok(Nil)
  }
}

fn invoke(
  value: String,
  bound: ToolCall,
  service: Service,
) -> Result(ToolOutput, ToolFailure) {
  let assert True = value == bound.call_id
  send(service.trace, Invoked(value))
  case value {
    "trapping" -> wait_for_exit(service.gates)
    _ -> wait_for_release(value, service.gates)
  }
  reply(value)
}

fn reply(value: String) {
  case value {
    "failed" -> Error(ToolFailure("failed"))
    "exception" -> panic as "test failure"
    "read-budget" -> get_budget_reply(value, 200_000)
    "write-budget" -> get_budget_reply(value, 100_000)
    "lost" -> stop_task(ToolFailure("unreachable"))
    _ -> Ok(text_output(value))
  }
}

fn stop_task(reason) {
  kill(self())
  Error(reason)
}

fn wait_for_release(
  id: String,
  gates: Option(Subject(#(String, Subject(Nil)))),
) {
  case gates {
    None -> Nil
    Some(gate) -> {
      let release = new_subject()
      send(gate, #(id, release))
      receive_forever(release)
    }
  }
}

fn run(parts: List(AssistantPart), capacity: Int) {
  let trace = new_subject()
  let result =
    tool_batch(
      batch(parts),
      controls(trace),
      Service(trace, None),
      read_capacity: capacity,
    )
  send(trace, End)
  #(result, collect(trace, []))
}

fn collect(trace: Subject(Trace), events: List(Trace)) {
  case receive_forever(trace) {
    End -> reverse(events)
    event -> collect(trace, [event, ..events])
  }
}

fn interrupted() {
  let assert #(
    Ok([Stored(Observation(_, Some(bound), WorkerStopped(WorkerKilled))), next]),
    trace,
  ) = run([write("lost"), write("after")], 1)
  #(bound, next, trace)
}

fn invalid_input() {
  let assert #(Ok([Stored(Observation(p, None, NotDispatched(_)))]), trace) =
    run([ToolUse("bad", "write", int(7))], 1)
  #(p, trace)
}

fn failed_store() {
  let assert #(Error(reason), _) = run([write("crash")], 1)
  let assert AgentError(Some(run), _, ToolRunnerFailed(_)) = get_cause(reason)
  run
}

fn start(parts: List(AssistantPart)) {
  let gates = new_subject()
  let trace = new_subject()
  let result = new_subject()
  let _pid =
    spawn(fn() {
      send(
        result,
        tool_batch(
          batch(parts),
          controls(trace),
          Service(trace, Some(gates)),
          read_capacity: 2,
        ),
      )
    })
  #(gates, result)
}

fn parallel_reads() {
  let #(gates, result) = start([read("a"), read("b"), read("c")])
  let #(left, first) = receive_forever(gates)
  let #(right, second) = receive_forever(gates)
  send(second, Nil)
  let #(next, third) = receive_forever(gates)
  send(third, Nil)
  send(first, Nil)
  #(sort([left, right], compare), next, receive_forever(result))
}

fn stop_owner() {
  let gates = new_subject()
  let trace = new_subject()
  let owner =
    spawn_unlinked(fn() {
      tool_batch(
        batch([read("a")]),
        controls(trace),
        Service(trace, Some(gates)),
        read_capacity: 1,
      )
    })
  let assert #("a", gate) = receive_forever(gates)
  let assert Ok(worker) = subject_owner(gate)
  let selector =
    new_selector() |> select_specific_monitor(monitor(worker), identity)
  kill(owner)
  let assert ProcessDown(_, stopped, _) = selector_receive_forever(selector)
  case stopped == worker {
    True -> Ok(Nil)
    False -> Error(stopped)
  }
}

fn held_reads() {
  let #(gates, result) =
    start([read("unstored"), read("other"), write("later")])
  let #(left, first) = receive_forever(gates)
  let #(right, second) = receive_forever(gates)
  send(first, Nil)
  send(second, Nil)
  #(receive_forever(result), sort([left, right], compare))
}

fn count_after_exit() {
  let blocked = new_subject()
  let trace = new_subject()
  let owner =
    spawn_unlinked(fn() {
      let settings =
        Controls(..controls(trace), store: fn(_) {
          let gate = new_subject()
          send(blocked, gate)
          receive_forever(gate)
          Ok(Nil)
        })
      tool_batch(
        batch([write("a"), write("b")]),
        settings,
        Service(trace, None),
        read_capacity: 1,
      )
    })
  let gate = receive_forever(blocked)
  let assert Ok(coordinator) = subject_owner(gate)
  let selector =
    new_selector() |> select_specific_monitor(monitor(owner), identity)
  kill(owner)
  let assert ProcessDown(_, _, _) = selector_receive_forever(selector)
  count_starts(coordinator, fn() { send(gate, Nil) })
}

@external(erlang, "dream_agent_batch_fixture", "count_starts")
fn count_starts(coordinator: Pid, release: fn() -> Nil) -> Int

fn wait_for_exit(gates: Option(Subject(#(String, Subject(Nil))))) {
  let assert Some(gate) = gates
  trap_exits(True)
  let selector = new_selector() |> select_trapped_exits(identity)
  send(gate, #("trapping", new_subject()))
  let _exit = selector_receive_forever(selector)
  Nil
}

fn stop_trapping_worker() {
  let gates = new_subject()
  let trace = new_subject()
  let owner =
    spawn_unlinked(fn() {
      tool_batch(
        batch([read("trapping")]),
        controls(trace),
        Service(trace, Some(gates)),
        read_capacity: 1,
      )
    })
  let assert #("trapping", gate) = receive_forever(gates)
  let assert Ok(worker) = subject_owner(gate)
  let selector =
    new_selector() |> select_specific_monitor(monitor(worker), identity)
  kill(owner)
  let assert ProcessDown(_, _, reason) = selector_receive_forever(selector)
  reason
}

fn stop_after_commit() {
  let gates = new_subject()
  let trace = new_subject()
  let blocked = new_subject()
  let owner =
    spawn_unlinked(fn() {
      let settings =
        Controls(..controls(trace), store: fn(_) {
          let release = new_subject()
          send(blocked, release)
          receive_forever(release)
          Ok(Nil)
        })
      tool_batch(
        batch([read("trapping"), read("saving"), read("queued")]),
        settings,
        Service(trace, Some(gates)),
        read_capacity: 2,
      )
    })
  let #(first, left) = receive_forever(gates)
  let #(_, right) = receive_forever(gates)
  let #(trapping, saving) = case first {
    "trapping" -> #(left, right)
    _ -> #(right, left)
  }
  let assert Ok(worker) = subject_owner(trapping)
  let selector =
    new_selector() |> select_specific_monitor(monitor(worker), identity)
  send(saving, Nil)
  let gate = receive_forever(blocked)
  let owner_selector =
    new_selector() |> select_specific_monitor(monitor(owner), identity)
  kill(owner)
  let assert ProcessDown(_, _, _) = selector_receive_forever(owner_selector)
  send(gate, Nil)
  let assert ProcessDown(_, _, reason) = selector_receive_forever(selector)
  reason
}

fn get_read_tool(name) {
  let assert Some(budget) = create_memory_budget(HeapWords(200_000))
  Ok(operation(name) |> set_read_only |> set_memory(budget))
}

fn get_budget_reply(value, words) {
  let assert True = get_heap(Nil) == words
  Ok(text_output(value))
}

@external(erlang, "dream_agent_worker_fixture", "inspect")
fn get_heap(value: Nil) -> Int
