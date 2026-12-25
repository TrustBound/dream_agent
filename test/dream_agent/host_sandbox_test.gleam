//// Exercise the public host adapter through a recorded execution port.

import dream_access.{Actor, ForPerson, Principal}
import dream_agent/action.{AttemptId}
import dream_agent/error.{AgentError}
import dream_agent/failure.{
  type SandboxFailure, BackendUnavailable, RemoteRestrictionsChanged,
}
import dream_agent/identity.{RemoteJobId, RunId}
import dream_agent/outcome.{SandboxFailed}
import dream_agent/sandbox.{
  type HostProfile, type HostSystem, type JobTransport, type RemoteDispatch,
  type RemoteJob, Bubblewrap, HostProfile, Linux, MacOS, ReadOnly,
  RemoteDispatch, RemoteJob, RemoteReply, RemoteTransport, Request, Scope,
  Seatbelt, run_operation, stop_session,
}
import dream_errors.{Conflict, Unavailable}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{nil}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/option.{None, Some}
import snippets/host_session.{start_host}

type Plan =
  HostProfile(String)

type Event {
  Inspected
  Opened(RemoteJob(Plan))
  Ran(RemoteDispatch(Plan, String))
  Closed(RemoteJob(Plan))
}

type Port {
  Port(
    events: Subject(Event),
    host: Result(HostSystem, SandboxFailure),
    observed: Plan,
  )
}

pub fn tests() -> TestSuite {
  describe("Host sandbox", [
    it(
      "select bubblewrap for a Linux workspace and preserve the admitted operation",
      fn() {
        // Arrange
        let port = Port(new_subject(), Ok(Linux), profile(Bubblewrap))
        let assert Ok(session) = start(port)
        let request =
          Request(
            RunId(nil),
            Actor(ForPerson(Principal("lee", "org", [])), []),
            "compile",
          )
        // Act
        let result = run_operation(session, request)
        let closed = stop_session(session)
        let actual = #(
          result,
          closed,
          receive_forever(port.events),
          receive_forever(port.events),
          receive_forever(port.events),
          receive_forever(port.events),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok("ok"),
          Ok(Nil),
          Inspected,
          Opened(job(Bubblewrap)),
          Ran(RemoteDispatch(
            job(Bubblewrap),
            AttemptId(nil),
            request.actor,
            "compile",
          )),
          Closed(job(Bubblewrap)),
        ))
        |> or_fail_with("Linux jobs must retain their scoped plan")
      },
    ),
    it("select Seatbelt for the reported macOS execution host", fn() {
      // Arrange
      let port = Port(new_subject(), Ok(MacOS), profile(Seatbelt))
      // Act
      let assert Ok(session) = start(port)
      let actual = #(
        stop_session(session),
        receive_forever(port.events),
        receive_forever(port.events),
        receive_forever(port.events),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Nil),
        Inspected,
        Opened(job(Seatbelt)),
        Closed(job(Seatbelt)),
      ))
      |> or_fail_with("Match the operating system of the executing port")
    }),
    it("reject an unavailable platform before reserving a job", fn() {
      // Arrange
      let reason = BackendUnavailable("missing host support")
      let port = Port(new_subject(), Error(reason), profile(Bubblewrap))
      // Act
      let actual =
        start_host(
          RemoteTransport(..engine(), reserve: fn(_) { panic }),
          port,
          identify,
          "run",
          ["output"],
          "isolated",
          scope(),
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Unavailable("Sandbox backend unavailable", cause(reason))),
      )
      |> or_fail_with("No command or reservation without host isolation")
    }),
    it(
      "reject a backend substitution and release the originally selected workspace",
      fn() {
        // Arrange
        let port = Port(new_subject(), Ok(MacOS), profile(Bubblewrap))
        // Act
        let opened = start(port)
        let actual = #(
          opened,
          receive_forever(port.events),
          receive_forever(port.events),
          receive_forever(port.events),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(Conflict(
            "Remote restrictions changed",
            cause(RemoteRestrictionsChanged(RemoteJobId("host"))),
          )),
          Inspected,
          Opened(job(Seatbelt)),
          Closed(job(Seatbelt)),
        ))
        |> or_fail_with("Cleanup must target the reserved workspace")
      },
    ),
    it("refuse an extra writable directory even when the host matches", fn() {
      // Arrange
      let port =
        Port(
          new_subject(),
          Ok(Linux),
          HostProfile(..profile(Bubblewrap), writable: ["output", "settings"]),
        )
      // Act
      let actual = start(port)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Remote restrictions changed",
          cause(RemoteRestrictionsChanged(RemoteJobId("host"))),
        )),
      )
      |> or_fail_with("A widened workspace must fail closed")
    }),
  ])
}

fn profile(isolation) {
  HostProfile(isolation, "run", ReadOnly, ["output"], "isolated")
}

fn scope() {
  Scope("org", RunId(nil))
}

fn job(isolation) {
  RemoteJob(RemoteJobId("host"), scope(), profile(isolation))
}

fn cause(failure) {
  AgentError(Some(RunId(nil)), None, SandboxFailed(failure))
}

fn start(port: Port) {
  start_host(engine(), port, identify, "run", ["output"], "isolated", scope())
}

fn identify(port: Port) {
  send(port.events, Inspected)
  port.host
}

fn engine() -> JobTransport(Port, Plan, String, String) {
  RemoteTransport(
    fn(_) { RemoteJobId("host") },
    open,
    fn(_, _, _) { Ok(Nil) },
    fn(_) { AttemptId(nil) },
    execute,
    close,
  )
}

fn open(port: Port, expected: RemoteJob(Plan)) {
  send(port.events, Opened(expected))
  Ok(RemoteJob(..expected, restrictions: port.observed))
}

fn execute(port: Port, call: RemoteDispatch(Plan, String)) {
  send(port.events, Ran(call))
  Ok(RemoteReply(call.job, call.attempt, "ok"))
}

fn close(port: Port, expected: RemoteJob(Plan)) {
  send(port.events, Closed(expected))
  Ok(expected)
}
