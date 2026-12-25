//// A recorded engine port. Only the engine can verify kernel isolation.

import dream_access.{Actor, ForPerson, Principal}
import dream_agent/action.{AttemptId}
import dream_agent/error.{AgentError}
import dream_agent/failure.{
  type SandboxFailure, CleanupFailed, RemoteDisconnected,
  RemoteRestrictionsChanged, SandboxInterrupted,
}
import dream_agent/identity.{RemoteJobId, RunId}
import dream_agent/outcome.{SandboxFailed}
import dream_agent/sandbox.{
  type ContainerProfile, type JobTransport, type RemoteDispatch, type RemoteJob,
  type RemoteReply, ContainerProfile, GVisor, Mount, OtherRuntime, ReadOnly,
  RemoteDispatch, RemoteJob, RemoteReply, RemoteTransport, Request, Scope,
  Writable, run_operation, stop_session,
}
import dream_errors.{Conflict, Failed, Unavailable}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{nil}
import gleam/dynamic.{string}
import gleam/erlang/process.{
  type Pid, type Subject, is_alive, new_subject, receive_forever, self, send,
  spawn_unlinked,
}
import gleam/option.{None, Some}
import gleam/result.{map, replace}
import snippets/container_session.{start_container}

type Controls {
  Controls(network: String, execution: String)
}

type Plan =
  ContainerProfile(Controls)

type Event {
  Created(RemoteJob(Plan))
  Running(RemoteDispatch(Plan, String), Pid)
  Removed(RemoteJob(Plan))
}

type Port {
  Port(
    events: Subject(Event),
    observed: Plan,
    result: Result(String, SandboxFailure),
    cleanup: Result(Nil, SandboxFailure),
  )
}

pub fn tests() -> TestSuite {
  describe("gVisor engine", [
    it("refuse substituted execution controls before execution", fn() {
      // Arrange
      let port =
        Port(
          ..fixture(),
          observed: ContainerProfile(
            ..profile(),
            controls: Controls("isolated", "other"),
          ),
        )
      // Act
      let actual = start(port)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Remote restrictions changed",
          cause(RemoteRestrictionsChanged(job().id)),
        )),
      )
      |> or_fail_with(
        "Compare the effective execution controls with the scoped request",
      )
    }),
    it("refuse substituted network controls before execution", fn() {
      // Arrange
      let port =
        Port(
          ..fixture(),
          observed: ContainerProfile(
            ..profile(),
            controls: Controls("other", "build"),
          ),
        )
      // Act
      let actual = start(port)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Remote restrictions changed",
          cause(RemoteRestrictionsChanged(job().id)),
        )),
      )
      |> or_fail_with(
        "Compare the effective network controls with the scoped request",
      )
    }),
    it("refuse substituted image before execution", fn() {
      // Arrange
      let port =
        Port(
          ..fixture(),
          observed: ContainerProfile(..profile(), image: "alternate"),
        )
      // Act
      let actual = start(port)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Remote restrictions changed",
          cause(RemoteRestrictionsChanged(job().id)),
        )),
      )
      |> or_fail_with("Compare the effective image with the scoped request")
    }),
    it(
      "carry the scoped mount and execution profile through dispatch and removal",
      fn() {
        // Arrange
        let port = fixture()
        let assert Ok(session) = start(port)
        // Act
        let result = run_operation(session, request("read"))
        let closed = stop_session(session)
        let assert Created(created) = receive_forever(port.events)
        let assert Running(call, worker) = receive_forever(port.events)
        let actual = #(
          result,
          closed,
          created,
          call,
          receive_forever(port.events),
          is_alive(worker),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok("contents"),
          Ok(Nil),
          job(),
          RemoteDispatch(job(), AttemptId(nil), request("read").actor, "read"),
          Removed(job()),
          False,
        ))
        |> or_fail_with(
          "The original gVisor reservation must own the entire job",
        )
      },
    ),
    it("reject a runtime substitution before admitting the first command", fn() {
      // Arrange
      let port =
        Port(
          ..fixture(),
          observed: ContainerProfile(
            ..profile(),
            isolation: OtherRuntime("runc"),
          ),
        )
      // Act
      let result = start(port)
      let actual = #(
        result,
        receive_forever(port.events),
        receive_forever(port.events),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Conflict(
          "Remote restrictions changed",
          cause(RemoteRestrictionsChanged(job().id)),
        )),
        Created(job()),
        Removed(job()),
      ))
      |> or_fail_with("Never fall back to another runtime")
    }),
    it(
      "release the original mount set when the engine reports a writable root",
      fn() {
        // Arrange
        let port =
          Port(
            ..fixture(),
            observed: ContainerProfile(..profile(), root: Writable),
          )
        // Act
        let result = start(port)
        let actual = #(
          result,
          receive_forever(port.events),
          receive_forever(port.events),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(Conflict(
            "Remote restrictions changed",
            cause(RemoteRestrictionsChanged(job().id)),
          )),
          Created(job()),
          Removed(job()),
        ))
        |> or_fail_with("A writable root changes the effective contract")
      },
    ),
    it("reject a host mount substituted for an authorized workspace", fn() {
      // Arrange
      let port =
        Port(
          ..fixture(),
          observed: ContainerProfile(..profile(), mounts: [
            Mount("/", "/workspace", Writable),
          ]),
        )
      // Act
      let actual = start(port)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Remote restrictions changed",
          cause(RemoteRestrictionsChanged(job().id)),
        )),
      )
      |> or_fail_with("Validate the source as well as the guest destination")
    }),
    it("preserve engine loss and failed teardown separately", fn() {
      // Arrange
      let lost = RemoteDisconnected(job().id, string("engine lost"))
      let cleanup = CleanupFailed("unconfirmed removal")
      let port = Port(..fixture(), result: Error(lost), cleanup: Error(cleanup))
      let assert Ok(session) = start(port)
      // Act
      let result = run_operation(session, request("read"))
      let actual = #(result, stop_session(session))
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Unavailable("Remote sandbox disconnected", cause(lost))),
        Error(Failed("Sandbox cleanup failed", cause(cleanup))),
      ))
      |> or_fail_with(
        "Uncertain work and uncertain teardown require separate reconciliation",
      )
    }),
    it(
      "interrupt outstanding work and request removal of the original job",
      fn() {
        // Arrange
        let port = fixture()
        let assert Ok(session) = start(port)
        let assert Created(_) = receive_forever(port.events)
        let replies = new_subject()
        let _caller =
          spawn_unlinked(fn() {
            send(replies, run_operation(session, request("block")))
          })
        let assert Running(_, worker) = receive_forever(port.events)
        // Act
        let closed = stop_session(session)
        let actual = #(
          closed,
          receive_forever(replies),
          receive_forever(port.events),
          is_alive(worker),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok(Nil),
          Error(Unavailable(
            "Sandbox session interrupted",
            cause(SandboxInterrupted(None)),
          )),
          Removed(job()),
          False,
        ))
        |> or_fail_with(
          "Session close interrupts the worker and verifies the container release",
        )
      },
    ),
  ])
}

fn profile() {
  ContainerProfile(
    GVisor,
    "fixture/build",
    ReadOnly,
    [Mount("source", "/src", ReadOnly), Mount("output", "/workspace", Writable)],
    Controls("isolated", "build"),
  )
}

fn job() {
  RemoteJob(RemoteJobId("job"), Scope("org", RunId(nil)), profile())
}

fn fixture() {
  Port(new_subject(), profile(), Ok("contents"), Ok(Nil))
}

fn request(operation) {
  Request(
    RunId(nil),
    Actor(ForPerson(Principal("lee", "org", [])), []),
    operation,
  )
}

fn cause(failure) {
  AgentError(Some(RunId(nil)), None, SandboxFailed(failure))
}

fn start(port: Port) {
  let plan = profile()
  start_container(
    engine(),
    port,
    plan.image,
    plan.mounts,
    plan.controls,
    job().scope,
  )
}

fn engine() -> JobTransport(Port, Plan, String, String) {
  RemoteTransport(
    fn(_) { job().id },
    open,
    fn(_, _, _) { Ok(Nil) },
    fn(_) { AttemptId(nil) },
    execute,
    close,
  )
}

fn open(port: Port, expected: RemoteJob(Plan)) {
  send(port.events, Created(expected))
  Ok(RemoteJob(..expected, restrictions: port.observed))
}

fn execute(
  port: Port,
  call: RemoteDispatch(Plan, String),
) -> Result(RemoteReply(Plan, String), SandboxFailure) {
  send(port.events, Running(call, self()))
  case call.operation {
    "block" -> receive_forever(new_subject())
    _ -> map(port.result, RemoteReply(call.job, call.attempt, _))
  }
}

fn close(port: Port, expected: RemoteJob(Plan)) {
  send(port.events, Removed(expected))
  replace(port.cleanup, expected)
}
