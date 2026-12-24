//// Exercise a trusted in-memory backend with observed lifecycle boundaries.

import dream_access.{
  type Actor, Actor, AsItself, ForPerson, GrantId, Principal, StandingInFor,
  create_agent_ref,
}
import dream_agent/error.{type AgentError, AgentError}
import dream_agent/failure.{
  type SandboxFailure, BackendCrashed, BackendUnavailable, CleanupFailed,
  OperationDenied, OperationFailed, SandboxInterrupted, SandboxMismatch,
}
import dream_agent/identity.{RunId}
import dream_agent/outcome.{SandboxFailed}
import dream_agent/sandbox.{
  type Request, type Sandbox, type Scope, type Session, Request, Sandbox, Scope,
}
import dream_errors.{type Error, Conflict, Failed, Unavailable, get_message}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil}
import gleam/erlang/process.{
  type Pid, type Subject, is_alive, kill, monitor, new_selector, new_subject,
  receive_forever, select_specific_monitor, selector_receive_forever, self, send,
  spawn, spawn_unlinked,
}
import gleam/function.{identity}
import gleam/option.{None, Some}
import snippets/sandbox_session.{close_workspace, open_workspace, perform_work}

type Settings {
  Settings(
    image: String,
    observed: Subject(Event),
    cleanup: Result(Nil, SandboxFailure),
  )
}

type Event {
  Opened(Pid, String, Scope)
  Working(Pid)
  Closed(Pid)
}

type Work {
  Read(String)
  Block
  Raise
  Fail
  Die
}

type Workspace {
  Workspace(settings: Settings, scope: Scope, running: Subject(Pid))
}

pub fn tests() -> TestSuite {
  describe("Sandbox session", [
    it("open the exact image and run scope supplied by the owner", fn() {
      // Arrange
      let observed = new_subject()
      let backend = fixture(observed)
      let selected = Settings(..backend.settings, image: "special")
      let assert Ok(session) =
        open_workspace(Sandbox(..backend, settings: selected), scope())
      // Act
      let assert Opened(_, image, binding) = receive_forever(observed)
      let actual = #(image, binding)
      let assert Ok(Nil) = close_workspace(session)
      // Assert
      actual
      |> should
      |> be_equal(#("special", Scope("red", RunId(nil))))
      |> or_fail_with(
        "Expected the sandbox to open the exact image and run scope supplied by the owner",
      )
    }),
    it(
      "use the resource selected during opening for the permitted operation",
      fn() {
        // Arrange
        let observed = new_subject()
        let backend = fixture(observed)
        let assert Ok(session) = open_workspace(backend, scope())
        let assert Opened(_owner, "build", _) = receive_forever(observed)
        // Act
        let actual = perform_work(session, request(Read("result")))
        let assert Ok(Nil) = close_workspace(session)
        // Assert
        actual
        |> should
        |> be_equal(Ok("build/red/result"))
        |> or_fail_with(
          "Expected the sandbox to use the resource selected during opening for the permitted operation",
        )
      },
    ),
    it("recheck permission for the same operation after an actor change", fn() {
      // Arrange
      let observed = new_subject()
      let backend = fixture(observed)
      let assert Ok(session) = open_workspace(backend, scope())
      let assert Opened(_owner, "build", _) = receive_forever(observed)
      let assert Ok(_) = perform_work(session, request(Read("result")))
      let revised =
        Request(..request(Read("result")), actor: person("revoked", "red"))
      // Act
      let actual = perform_work(session, revised)
      let assert Ok(Nil) = close_workspace(session)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Sandbox operation denied",
          cause(OperationDenied("removed")),
        )),
      )
      |> or_fail_with(
        "Expected the sandbox to recheck permission for the same operation after an actor change",
      )
    }),
    it(
      "check the delegated person's organization before contacting the backend",
      fn() {
        // Arrange
        let observed = new_subject()
        let backend = fixture(observed)
        let assert Ok(session) = open_workspace(backend, scope())
        let assert Opened(_owner, "build", _) = receive_forever(observed)
        let guest =
          Actor(
            StandingInFor(Principal("lee", "blue", []), GrantId("grant")),
            [],
          )
        let work = Request(..request(Block), actor: guest)
        // Act
        let actual = perform_work(session, work)
        let assert Ok(Nil) = close_workspace(session)
        // Assert
        actual
        |> should
        |> be_equal(
          Error(Conflict("Sandbox scope changed", cause(SandboxMismatch))),
        )
        |> or_fail_with(
          "Expected the sandbox to check the delegated person's organization before contacting the backend",
        )
      },
    ),
    it("use the agent's own organization independently of its sponsor", fn() {
      // Arrange
      let observed = new_subject()
      let backend = fixture(observed)
      let assert Ok(session) = open_workspace(backend, scope())
      let assert Opened(_owner, "build", _) = receive_forever(observed)
      let agent =
        Actor(
          AsItself(create_agent_ref(nil), "blue", [Principal("lee", "red", [])]),
          [],
        )
      let work = Request(..request(Block), actor: agent)
      // Act
      let actual = perform_work(session, work)
      let assert Ok(Nil) = close_workspace(session)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict("Sandbox scope changed", cause(SandboxMismatch))),
      )
      |> or_fail_with(
        "Expected the sandbox to use the agent's own organization independently of its sponsor",
      )
    }),
    it("refuse a different run even within the same organization", fn() {
      // Arrange
      let observed = new_subject()
      let backend = fixture(observed)
      let assert Ok(session) = open_workspace(backend, scope())
      let assert Opened(_owner, "build", _) = receive_forever(observed)
      let work = Request(..request(Block), run: RunId(max))
      // Act
      let actual = perform_work(session, work)
      let assert Ok(Nil) = close_workspace(session)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict("Sandbox scope changed", cause(SandboxMismatch))),
      )
      |> or_fail_with(
        "Expected the sandbox to refuse a different run even within the same organization",
      )
    }),
    it("preserve a typed operation failure", fn() {
      // Arrange
      let observed = new_subject()
      let backend = fixture(observed)
      let assert Ok(session) = open_workspace(backend, scope())
      let assert Opened(_owner, "build", _) = receive_forever(observed)
      // Act
      let actual = perform_work(session, request(Fail))
      let assert Ok(Nil) = close_workspace(session)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Sandbox operation failed",
          cause(OperationFailed("missing")),
        )),
      )
      |> or_fail_with(
        "Expected the sandbox to preserve a typed operation failure",
      )
    }),
    it("return a private cause when the operation raises", fn() {
      // Arrange
      let observed = new_subject()
      let backend = fixture(observed)
      let assert Ok(session) = open_workspace(backend, scope())
      let assert Opened(_owner, "build", _) = receive_forever(observed)
      // Act
      let assert Error(Failed(
        label,
        AgentError(_, _, SandboxFailed(BackendCrashed(_))),
      )) = perform_work(session, request(Raise))
      let actual = label
      let assert Ok(Nil) = close_workspace(session)
      // Assert
      actual
      |> should
      |> be_equal("Sandbox backend crashed")
      |> or_fail_with(
        "Expected the sandbox to return a private cause when the operation raises",
      )
    }),
    it("report a worker lost before it could answer", fn() {
      // Arrange
      let observed = new_subject()
      let backend = fixture(observed)
      let assert Ok(session) = open_workspace(backend, scope())
      let assert Opened(_owner, "build", _) = receive_forever(observed)
      // Act
      let assert Error(Failed(
        label,
        AgentError(_, _, SandboxFailed(BackendCrashed(_))),
      )) = perform_work(session, request(Die))
      let actual = label
      let assert Ok(Nil) = close_workspace(session)
      // Assert
      actual
      |> should
      |> be_equal("Sandbox backend crashed")
      |> or_fail_with(
        "Expected the sandbox to report a worker lost before it could answer",
      )
    }),
    it("fail opening without trying a different backend", fn() {
      // Arrange
      let backend = fixture(new_subject())
      let unavailable = Sandbox(..backend, open: refuse)
      // Act
      let actual = open_workspace(unavailable, scope())
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Unavailable(
          "Sandbox backend unavailable",
          cause(BackendUnavailable("offline")),
        )),
      )
      |> or_fail_with(
        "Expected the sandbox to fail opening without trying a different backend",
      )
    }),
    it("keep a private startup exception out of diagnostics", fn() {
      // Arrange
      let backend = fixture(new_subject())
      let broken = Sandbox(..backend, open: crash)
      // Act
      let assert Error(reason) = open_workspace(broken, scope())
      let actual = get_message(reason)
      // Assert
      actual
      |> should
      |> be_equal("Sandbox backend crashed")
      |> or_fail_with(
        "Expected the sandbox to keep a private startup exception out of diagnostics",
      )
    }),
    it("finish cleanup on the opening process before returning", fn() {
      // Arrange
      let observed = new_subject()
      let backend = fixture(observed)
      let assert Ok(session) = open_workspace(backend, scope())
      let assert Opened(owner, "build", _) = receive_forever(observed)
      // Act
      let result = close_workspace(session)
      let actual = #(result, receive_forever(observed), is_alive(owner))
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(Nil), Closed(owner), False))
      |> or_fail_with(
        "Expected the sandbox to finish cleanup on the opening process before returning",
      )
    }),
    it("refuse operations on a closed session", fn() {
      // Arrange
      let observed = new_subject()
      let backend = fixture(observed)
      let assert Ok(session) = open_workspace(backend, scope())
      let assert Opened(_owner, "build", _) = receive_forever(observed)
      let assert Ok(Nil) = close_workspace(session)
      // Act
      let actual = perform_work(session, request(Read("result")))
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Unavailable(
          "Sandbox session interrupted",
          cause(SandboxInterrupted(None)),
        )),
      )
      |> or_fail_with(
        "Expected the sandbox to refuse operations on a closed session",
      )
    }),
    it("report a failed close without retaining a session", fn() {
      // Arrange
      let observed = new_subject()
      let backend = fixture(observed)
      let settings =
        Settings(..backend.settings, cleanup: Error(CleanupFailed("dispose")))
      let assert Ok(session) =
        open_workspace(Sandbox(..backend, settings:), scope())
      let assert Opened(owner, _, _) = receive_forever(observed)
      // Act
      let answer = close_workspace(session)
      let actual = #(answer, is_alive(owner))
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Failed("Sandbox cleanup failed", cause(CleanupFailed("dispose")))),
        False,
      ))
      |> or_fail_with(
        "Expected the sandbox to report a failed close without retaining a session",
      )
    }),
    it(
      "release blocked work and the backend before returning from shutdown",
      fn() {
        // Arrange
        let observed = new_subject()
        let backend = Sandbox(..fixture(observed), close: close_blocked)
        let assert Ok(session) = open_workspace(backend, scope())
        let assert Opened(owner, "build", _) = receive_forever(observed)
        let result = new_subject()
        let _caller = spawn(fn() { run_blocked(session, result) })
        let assert Working(worker) = receive_forever(observed)
        // Act
        let assert Ok(Nil) = close_workspace(session)
        let actual = #(
          receive_forever(result),
          receive_forever(observed),
          is_alive(worker),
          is_alive(owner),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(Unavailable(
            "Sandbox session interrupted",
            cause(SandboxInterrupted(None)),
          )),
          Closed(owner),
          False,
          False,
        ))
        |> or_fail_with(
          "Expected the sandbox to release blocked work and the backend before returning from shutdown",
        )
      },
    ),
    it(
      "reap blocked work and release the backend after abrupt owner loss",
      fn() {
        // Arrange
        let ready = new_subject()
        let observed = new_subject()
        let owner = spawn_unlinked(fn() { run_owner(observed, ready) })
        let session = receive_forever(ready)
        let assert Opened(manager, _, _) = receive_forever(observed)
        let result = new_subject()
        let _caller = spawn(fn() { run_blocked(session, result) })
        let assert Working(worker) = receive_forever(observed)
        // Act
        kill(owner)
        let actual = #(
          receive_forever(result),
          receive_forever(observed),
          is_alive(worker),
          is_alive(manager),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(Unavailable(
            "Sandbox session interrupted",
            cause(SandboxInterrupted(None)),
          )),
          Closed(manager),
          False,
          False,
        ))
        |> or_fail_with(
          "Expected the sandbox to reap blocked work and release the backend after abrupt owner loss",
        )
      },
    ),
    it("retain cleanup failure on loss of the owning process", fn() {
      // Arrange
      let ready = new_subject()
      let observed = new_subject()
      let owner = spawn_unlinked(fn() { run_failing_owner(observed, ready) })
      let session = receive_forever(ready)
      let assert Opened(manager, _, _) = receive_forever(observed)
      let result = new_subject()
      let _caller = spawn(fn() { run_blocked(session, result) })
      let assert Working(worker) = receive_forever(observed)
      // Act
      kill(owner)
      let actual = #(
        receive_forever(result),
        receive_forever(observed),
        is_alive(worker),
        is_alive(manager),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Unavailable(
          "Sandbox session interrupted",
          cause(SandboxInterrupted(Some(CleanupFailed("dispose")))),
        )),
        Closed(manager),
        False,
        False,
      ))
      |> or_fail_with(
        "Expected the sandbox to retain cleanup failure on loss of the owning process",
      )
    }),
    it("preserve the loss of the resource process as a backend crash", fn() {
      // Arrange
      let observed = new_subject()
      let backend = fixture(observed)
      let assert Ok(session) = open_workspace(backend, scope())
      let assert Opened(owner, "build", _) = receive_forever(observed)
      let result = new_subject()
      let _caller = spawn(fn() { run_blocked(session, result) })
      let assert Working(worker) = receive_forever(observed)
      // Act
      let watch =
        new_selector() |> select_specific_monitor(monitor(worker), identity)
      kill(owner)
      let assert Error(Failed(
        label,
        AgentError(_, _, SandboxFailed(BackendCrashed(_))),
      )) = receive_forever(result)
      let _down = selector_receive_forever(watch)
      let actual = #(label, is_alive(worker))
      // Assert
      actual
      |> should
      |> be_equal(#("Sandbox backend crashed", False))
      |> or_fail_with(
        "Expected the sandbox to preserve the loss of the resource process as a backend crash",
      )
    }),
  ])
}

fn scope() -> Scope {
  Scope("red", RunId(nil))
}

fn person(id: String, organization: String) -> Actor {
  Actor(ForPerson(Principal(id, organization, [])), [])
}

fn request(operation: Work) -> Request(Work) {
  Request(RunId(nil), person("lee", "red"), operation)
}

fn fixture(
  observed: Subject(Event),
) -> Sandbox(Settings, Workspace, Work, String) {
  Sandbox(Settings("build", observed, Ok(Nil)), open, authorize, execute, close)
}

fn open(settings: Settings, scope: Scope) -> Result(Workspace, SandboxFailure) {
  send(settings.observed, Opened(self(), settings.image, scope))
  Ok(Workspace(settings, scope, new_subject()))
}

fn refuse(
  _settings: Settings,
  _scope: Scope,
) -> Result(Workspace, SandboxFailure) {
  Error(BackendUnavailable("offline"))
}

fn crash(
  _settings: Settings,
  _scope: Scope,
) -> Result(Workspace, SandboxFailure) {
  panic as "private backend exception"
}

fn authorize(
  _scope: Scope,
  actor: Actor,
  _work: Work,
) -> Result(Nil, SandboxFailure) {
  case actor == person("lee", "red") {
    True -> Ok(Nil)
    False -> Error(OperationDenied("removed"))
  }
}

fn execute(
  resource: Workspace,
  _actor: Actor,
  work: Work,
) -> Result(String, SandboxFailure) {
  case work {
    Read(key) ->
      Ok(
        resource.settings.image
        <> "/"
        <> resource.scope.organization
        <> "/"
        <> key,
      )
    Block -> await_interruption(resource)
    Raise -> panic as "sensitive details"
    Die -> lose_worker()
    Fail -> Error(OperationFailed("missing"))
  }
}

fn await_interruption(resource: Workspace) -> Result(String, SandboxFailure) {
  send(resource.running, self())
  send(resource.settings.observed, Working(self()))
  receive_forever(new_subject())
}

fn lose_worker() -> Result(String, SandboxFailure) {
  kill(self())
  receive_forever(new_subject())
}

fn close_blocked(resource: Workspace) -> Result(Nil, SandboxFailure) {
  let worker = receive_forever(resource.running)
  case is_alive(worker) {
    True -> Error(CleanupFailed("active worker"))
    False -> close(resource)
  }
}

fn close(resource: Workspace) -> Result(Nil, SandboxFailure) {
  send(resource.settings.observed, Closed(self()))
  resource.settings.cleanup
}

fn cause(reason: SandboxFailure) -> AgentError {
  AgentError(Some(RunId(nil)), None, SandboxFailed(reason))
}

fn run_owner(
  observed: Subject(Event),
  ready: Subject(Session(Work, String)),
) -> Nil {
  run_session(fixture(observed), ready)
}

fn run_failing_owner(
  observed: Subject(Event),
  ready: Subject(Session(Work, String)),
) -> Nil {
  let backend = fixture(observed)
  let settings =
    Settings(..backend.settings, cleanup: Error(CleanupFailed("dispose")))
  run_session(Sandbox(..backend, settings:), ready)
}

fn run_session(
  backend: Sandbox(Settings, Workspace, Work, String),
  ready: Subject(Session(Work, String)),
) -> Nil {
  let assert Ok(session) = open_workspace(backend, scope())
  send(ready, session)
  receive_forever(new_subject())
}

fn run_blocked(
  session: Session(Work, String),
  reply: Subject(Result(String, Error(AgentError))),
) -> Nil {
  send(reply, perform_work(session, request(Block)))
}
