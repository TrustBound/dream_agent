//// Recorded service exchanges for remote sandbox control and dispatch.

import dream_access.{type Actor, Actor, ForPerson, Principal}
import dream_agent/action.{type AttemptId, AttemptId}
import dream_agent/error.{type AgentError, AgentError}
import dream_agent/failure.{
  type SandboxFailure, BackendCrashed, CleanupFailed, OperationDenied,
  RemoteAttemptChanged, RemoteDisconnected, RemoteJobChanged,
  RemoteRestrictionsChanged, RemoteScopeChanged, RemoteSetupFailed,
}
import dream_agent/identity.{RemoteJobId, RunId}
import dream_agent/outcome.{SandboxFailed}
import dream_agent/sandbox.{
  type RemoteDispatch, type RemoteEndpoint, type RemoteJob, type RemoteReply,
  type RemoteTransport, type Scope, type Session, RemoteDispatch, RemoteEndpoint,
  RemoteJob, RemoteReply, RemoteTransport, Request, Scope, run_operation,
  stop_session,
}
import dream_errors.{type Error, Conflict, Failed, Unavailable}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil}
import gleam/dynamic.{string}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/option.{None, Some}
import snippets/remote_session.{connect_workspace}

type Policy {
  Restrictions(writable: List(String), domains: List(String))
}

type Operation {
  Read(attempt: AttemptId, path: String)
}

type Event {
  Open(RemoteEndpoint, RemoteJob(Policy))
  Check(Scope, Actor, Operation)
  Execute(RemoteEndpoint, RemoteDispatch(Policy, Operation))
  Close(RemoteEndpoint, RemoteJob(Policy))
}

type Replay {
  Replay(
    history: Subject(Event),
    opened: Result(RemoteJob(Policy), SandboxFailure),
    authorized: Result(Nil, SandboxFailure),
    executed: Result(RemoteReply(Policy, String), SandboxFailure),
    closed: Result(RemoteJob(Policy), SandboxFailure),
  )
}

pub fn tests() -> TestSuite {
  describe("Remote sandbox", [
    it(
      "preserve the job, restrictions, scope and actor from acquisition through release",
      fn() {
        // Arrange
        let trace = replay()
        // Act
        let assert Ok(session) = connect(trace)
        let reply = perform(session)
        let cleanup = stop_session(session)
        let actual = #(
          reply,
          cleanup,
          receive_forever(trace.history),
          receive_forever(trace.history),
          receive_forever(trace.history),
          receive_forever(trace.history),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok("result"),
          Ok(Nil),
          Open(service(), job()),
          Check(job().scope, actor(), operation()),
          Execute(
            service(),
            RemoteDispatch(job(), AttemptId(nil), actor(), operation()),
          ),
          Close(service(), job()),
        ))
        |> or_fail_with(
          "Expected the remote backend to preserve the job, restrictions, scope and actor from acquisition through release",
        )
      },
    ),
    it("return transport loss on open without a local session", fn() {
      // Arrange
      let trace = Replay(..replay(), opened: Error(disconnect()))
      // Act
      let actual = connect(trace)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Unavailable("Remote sandbox disconnected", cause(disconnect()))),
      )
      |> or_fail_with(
        "Expected the remote backend to return transport loss on open without a local session",
      )
    }),
    it(
      "reject a different job at open and target cleanup only at the original job",
      fn() {
        // Arrange
        let trace =
          Replay(
            ..replay(),
            opened: Ok(RemoteJob(..job(), id: RemoteJobId("other"))),
          )
        // Act
        let opened = connect(trace)
        let assert Open(_, _) = receive_forever(trace.history)
        let actual = #(opened, receive_forever(trace.history))
        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(Conflict(
            "Remote job changed",
            cause(RemoteJobChanged(job().id, RemoteJobId("other"))),
          )),
          Close(service(), job()),
        ))
        |> or_fail_with(
          "Expected the remote backend to reject a different job at open and target cleanup only at the original job",
        )
      },
    ),
    it("reject a result with a different job", fn() {
      // Arrange
      let trace =
        Replay(
          ..replay(),
          executed: Ok(RemoteReply(
            RemoteJob(..job(), id: RemoteJobId("other")),
            AttemptId(nil),
            "foreign",
          )),
        )
      let assert Ok(session) = connect(trace)
      // Act
      let actual = perform(session)
      let assert Ok(Nil) = stop_session(session)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Remote job changed",
          cause(RemoteJobChanged(job().id, RemoteJobId("other"))),
        )),
      )
      |> or_fail_with(
        "Expected the remote backend to reject a result with a different job",
      )
    }),
    it(
      "reject a different organization at open and target cleanup only at the original job",
      fn() {
        // Arrange
        let trace =
          Replay(
            ..replay(),
            opened: Ok(RemoteJob(..job(), scope: Scope("foreign", RunId(nil)))),
          )
        // Act
        let opened = connect(trace)
        let assert Open(_, _) = receive_forever(trace.history)
        let actual = #(opened, receive_forever(trace.history))
        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(Conflict(
            "Remote scope changed",
            cause(RemoteScopeChanged(job().id)),
          )),
          Close(service(), job()),
        ))
        |> or_fail_with(
          "Expected the remote backend to reject a different organization at open and target cleanup only at the original job",
        )
      },
    ),
    it("reject a result with a different organization", fn() {
      // Arrange
      let trace =
        Replay(
          ..replay(),
          executed: Ok(RemoteReply(
            RemoteJob(..job(), scope: Scope("foreign", RunId(nil))),
            AttemptId(nil),
            "foreign",
          )),
        )
      let assert Ok(session) = connect(trace)
      // Act
      let actual = perform(session)
      let assert Ok(Nil) = stop_session(session)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Remote scope changed",
          cause(RemoteScopeChanged(job().id)),
        )),
      )
      |> or_fail_with(
        "Expected the remote backend to reject a result with a different organization",
      )
    }),
    it(
      "reject a different run at open and target cleanup only at the original job",
      fn() {
        // Arrange
        let trace =
          Replay(
            ..replay(),
            opened: Ok(RemoteJob(..job(), scope: Scope("org", RunId(max)))),
          )
        // Act
        let opened = connect(trace)
        let assert Open(_, _) = receive_forever(trace.history)
        let actual = #(opened, receive_forever(trace.history))
        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(Conflict(
            "Remote scope changed",
            cause(RemoteScopeChanged(job().id)),
          )),
          Close(service(), job()),
        ))
        |> or_fail_with(
          "Expected the remote backend to reject a different run at open and target cleanup only at the original job",
        )
      },
    ),
    it("reject a result with a different run", fn() {
      // Arrange
      let trace =
        Replay(
          ..replay(),
          executed: Ok(RemoteReply(
            RemoteJob(..job(), scope: Scope("org", RunId(max))),
            AttemptId(nil),
            "foreign",
          )),
        )
      let assert Ok(session) = connect(trace)
      // Act
      let actual = perform(session)
      let assert Ok(Nil) = stop_session(session)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Remote scope changed",
          cause(RemoteScopeChanged(job().id)),
        )),
      )
      |> or_fail_with(
        "Expected the remote backend to reject a result with a different run",
      )
    }),
    it(
      "reject changed restrictions at open and target cleanup only at the original job",
      fn() {
        // Arrange
        let trace =
          Replay(
            ..replay(),
            opened: Ok(
              RemoteJob(
                ..job(),
                restrictions: Restrictions(["/"], ["elsewhere.example"]),
              ),
            ),
          )
        // Act
        let opened = connect(trace)
        let assert Open(_, _) = receive_forever(trace.history)
        let actual = #(opened, receive_forever(trace.history))
        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(Conflict(
            "Remote restrictions changed",
            cause(RemoteRestrictionsChanged(job().id)),
          )),
          Close(service(), job()),
        ))
        |> or_fail_with(
          "Expected the remote backend to reject changed restrictions at open and target cleanup only at the original job",
        )
      },
    ),
    it("reject a result with changed restrictions", fn() {
      // Arrange
      let trace =
        Replay(
          ..replay(),
          executed: Ok(RemoteReply(
            RemoteJob(
              ..job(),
              restrictions: Restrictions(["/"], ["elsewhere.example"]),
            ),
            AttemptId(nil),
            "foreign",
          )),
        )
      let assert Ok(session) = connect(trace)
      // Act
      let actual = perform(session)
      let assert Ok(Nil) = stop_session(session)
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
        "Expected the remote backend to reject a result with changed restrictions",
      )
    }),
    it("reject a reply for a different dispatch of the same job", fn() {
      // Arrange
      let trace =
        Replay(
          ..replay(),
          executed: Ok(RemoteReply(job(), AttemptId(max), "foreign")),
        )
      let assert Ok(session) = connect(trace)
      // Act
      let actual = perform(session)
      let assert Ok(Nil) = stop_session(session)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Remote attempt changed",
          cause(RemoteAttemptChanged(AttemptId(nil), AttemptId(max))),
        )),
      )
      |> or_fail_with(
        "Expected the remote backend to reject a reply for a different dispatch of the same job",
      )
    }),
    it("retain the original restriction mismatch and failed release", fn() {
      // Arrange
      let trace =
        Replay(
          ..replay(),
          opened: Ok(
            RemoteJob(
              ..job(),
              restrictions: Restrictions(["/"], ["elsewhere.example"]),
            ),
          ),
          closed: Error(CleanupFailed("missing ack")),
        )
      // Act
      let actual = connect(trace)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Remote setup and cleanup failed",
          cause(RemoteSetupFailed(
            RemoteRestrictionsChanged(job().id),
            CleanupFailed("missing ack"),
          )),
        )),
      )
      |> or_fail_with(
        "Expected the remote backend to retain the original restriction mismatch and failed release",
      )
    }),
    it("retain both job mismatches when cleanup names the wrong target", fn() {
      // Arrange
      let trace =
        Replay(
          ..replay(),
          opened: Ok(RemoteJob(..job(), id: RemoteJobId("other"))),
          closed: Ok(RemoteJob(..job(), id: RemoteJobId("other"))),
        )
      // Act
      let actual = connect(trace)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Remote setup and cleanup failed",
          cause(RemoteSetupFailed(
            RemoteJobChanged(job().id, RemoteJobId("other")),
            RemoteJobChanged(job().id, RemoteJobId("other")),
          )),
        )),
      )
      |> or_fail_with(
        "Expected the remote backend to retain both job mismatches when cleanup names the wrong target",
      )
    }),
    it("refuse a denial without sending an operation", fn() {
      // Arrange
      let trace =
        Replay(..replay(), authorized: Error(OperationDenied("revoked")))
      let assert Ok(session) = connect(trace)
      // Act
      let result = perform(session)
      let assert Ok(Nil) = stop_session(session)
      let assert Open(_, _) = receive_forever(trace.history)
      let assert Check(_, _, _) = receive_forever(trace.history)
      let actual = #(result, receive_forever(trace.history))
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Failed(
          "Sandbox operation denied",
          cause(OperationDenied("revoked")),
        )),
        Close(service(), job()),
      ))
      |> or_fail_with(
        "Expected the remote backend to refuse a denial without sending an operation",
      )
    }),
    it(
      "retain uncertain dispatch after a disconnected service with no local fallback",
      fn() {
        // Arrange
        let trace = Replay(..replay(), executed: Error(disconnect()))
        let assert Ok(session) = connect(trace)
        // Act
        let result = perform(session)
        let assert Ok(Nil) = stop_session(session)
        let assert Open(_, _) = receive_forever(trace.history)
        let assert Check(_, _, _) = receive_forever(trace.history)
        let actual = #(
          result,
          receive_forever(trace.history),
          receive_forever(trace.history),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(Unavailable("Remote sandbox disconnected", cause(disconnect()))),
          Execute(
            service(),
            RemoteDispatch(job(), AttemptId(nil), actor(), operation()),
          ),
          Close(service(), job()),
        ))
        |> or_fail_with(
          "Expected the remote backend to retain uncertain dispatch after a disconnected service with no local fallback",
        )
      },
    ),
    it("reject cleanup evidence for the wrong job", fn() {
      // Arrange
      let trace =
        Replay(
          ..replay(),
          closed: Ok(RemoteJob(..job(), id: RemoteJobId("other"))),
        )
      let assert Ok(session) = connect(trace)
      // Act
      let actual = stop_session(session)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Remote job changed",
          cause(RemoteJobChanged(job().id, RemoteJobId("other"))),
        )),
      )
      |> or_fail_with(
        "Expected the remote backend to reject cleanup evidence for the wrong job",
      )
    }),
    it("retain a lost acknowledgement during cleanup", fn() {
      // Arrange
      let trace = Replay(..replay(), closed: Error(disconnect()))
      let assert Ok(session) = connect(trace)
      // Act
      let actual = stop_session(session)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Unavailable("Remote sandbox disconnected", cause(disconnect()))),
      )
      |> or_fail_with(
        "Expected the remote backend to retain a lost acknowledgement during cleanup",
      )
    }),
    it(
      "retain the original refusal when the remote release callback crashes",
      fn() {
        // Arrange
        let trace =
          Replay(
            ..replay(),
            opened: Ok(RemoteJob(..job(), id: RemoteJobId("other"))),
          )
        let adapter =
          RemoteTransport(..transport(trace), close: fn(_, _) {
            panic as "release failed"
          })
        // Act
        let actual =
          connect_workspace(
            adapter,
            job().restrictions,
            job().scope,
            service().url,
            service().api_key,
          )
        let assert Error(Failed(
          _,
          AgentError(
            _,
            _,
            SandboxFailed(RemoteSetupFailed(_, BackendCrashed(reason))),
          ),
        )) = actual
        // Assert
        actual
        |> should
        |> be_equal(
          Error(Failed(
            "Remote setup and cleanup failed",
            cause(RemoteSetupFailed(
              RemoteJobChanged(job().id, RemoteJobId("other")),
              BackendCrashed(reason),
            )),
          )),
        )
        |> or_fail_with(
          "Expected the remote backend to retain the original refusal when the remote release callback crashes",
        )
      },
    ),
  ])
}

fn job() -> RemoteJob(Policy) {
  RemoteJob(
    RemoteJobId("workspace"),
    Scope("org", RunId(nil)),
    Restrictions(["/workspace"], ["docs.example"]),
  )
}

fn actor() -> Actor {
  Actor(ForPerson(Principal("lee", "org", [])), [])
}

fn operation() -> Operation {
  Read(AttemptId(nil), "/workspace/doc")
}

fn service() -> RemoteEndpoint {
  RemoteEndpoint("https://sandbox.example", "fixture")
}

fn replay() -> Replay {
  Replay(
    new_subject(),
    Ok(job()),
    Ok(Nil),
    Ok(RemoteReply(job(), AttemptId(nil), "result")),
    Ok(job()),
  )
}

fn open(
  trace: Replay,
  endpoint: RemoteEndpoint,
  workspace: RemoteJob(Policy),
) -> Result(RemoteJob(Policy), SandboxFailure) {
  send(trace.history, Open(endpoint, workspace))
  trace.opened
}

fn authorize(
  trace: Replay,
  scope: Scope,
  by: Actor,
  work: Operation,
) -> Result(Nil, SandboxFailure) {
  send(trace.history, Check(scope, by, work))
  trace.authorized
}

fn run(
  trace: Replay,
  endpoint: RemoteEndpoint,
  dispatch: RemoteDispatch(Policy, Operation),
) -> Result(RemoteReply(Policy, String), SandboxFailure) {
  send(trace.history, Execute(endpoint, dispatch))
  trace.executed
}

fn close(
  trace: Replay,
  endpoint: RemoteEndpoint,
  workspace: RemoteJob(Policy),
) -> Result(RemoteJob(Policy), SandboxFailure) {
  send(trace.history, Close(endpoint, workspace))
  trace.closed
}

fn transport(trace: Replay) -> RemoteTransport(Policy, Operation, String) {
  RemoteTransport(
    fn(_) { job().id },
    fn(endpoint, workspace) { open(trace, endpoint, workspace) },
    fn(scope, actor, operation) { authorize(trace, scope, actor, operation) },
    fn(work: Operation) { work.attempt },
    fn(endpoint, dispatch) { run(trace, endpoint, dispatch) },
    fn(endpoint, workspace) { close(trace, endpoint, workspace) },
  )
}

fn connect(
  trace: Replay,
) -> Result(Session(Operation, String), Error(AgentError)) {
  connect_workspace(
    transport(trace),
    job().restrictions,
    job().scope,
    service().url,
    service().api_key,
  )
}

fn perform(
  session: Session(Operation, String),
) -> Result(String, Error(AgentError)) {
  run_operation(session, Request(job().scope.run, actor(), operation()))
}

fn cause(reason: SandboxFailure) -> AgentError {
  AgentError(Some(RunId(nil)), None, SandboxFailed(reason))
}

fn disconnect() -> SandboxFailure {
  RemoteDisconnected(job().id, string("private detail"))
}
