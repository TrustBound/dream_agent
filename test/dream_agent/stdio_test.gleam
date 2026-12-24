//// A sandbox resource owns a child process. The child exchanges bytes over
//// typed subjects so the suite needs no executable or system credentials.

import dream_access.{type Actor, Actor, ForPerson, Principal}
import dream_agent/error.{type AgentError, AgentError}
import dream_agent/failure.{
  type SandboxFailure, BackendUnavailable, CleanupFailed, ConnectionLost,
  InvalidDocument, OperationDenied, OperationFailed, SandboxInterrupted,
  UnfinishedLine, UnmatchedResponse,
}
import dream_agent/identity.{IntegerId, RunId}
import dream_agent/mcp.{
  type Answer, type ChildOutput, type Pending, type Session, type Stdio,
  type StdioEvent, type StdioOperation, ChildClosed, ChildFailed, Launch,
  Matched, Notification, Received, SandboxLost, StdioFailed, StdioStopped,
  Stdout, WriteLine,
}
import dream_agent/outcome.{McpFailed, SandboxFailed}
import dream_agent/sandbox.{type Sandbox, type Scope, Sandbox, Scope}
import dream_errors.{Failed, Invalid, NotFound, Unavailable}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{nil}
import gleam/dict.{from_list, new}
import gleam/dynamic.{string}
import gleam/erlang/process.{
  type Pid, type Subject, Killed, demonitor_process, is_alive, kill, monitor,
  new_selector, new_subject, receive_forever, select_specific_monitor,
  selector_receive_forever, self, send, spawn, spawn_unlinked,
}
import gleam/function.{identity}
import gleam/option.{None, Some}
import snippets/mcp_request.{start_ping}
import snippets/mcp_stdio.{close_files, open_files}

type Behavior {
  Accept
  Missing
  RejectLaunch
  RejectWrite
  BlockLaunch
  BlockWrite
  FailCleanup
  FailBoth
}

type Settings {
  Settings(behavior: Behavior, trace: Subject(Trace))
}

type Trace {
  Opened(scope: Scope, backend: Pid, child: Pid)
  Launched(
    actor: Actor,
    command: String,
    arguments: List(String),
    output: Subject(ChildOutput),
  )
  Blocked(worker: Pid)
  Wrote(bytes: BitArray)
  Ready
  Released
}

type Resource {
  Resource(settings: Settings, child: Pid, commands: Subject(ChildCommand))
}

type ChildCommand {
  Record(BitArray)
  Close
}

type Started {
  Started(
    session: Session,
    handle: Stdio,
    events: Subject(StdioEvent),
    trace: Subject(Trace),
    output: Subject(ChildOutput),
    child: Pid,
    backend: Pid,
  )
}

pub fn tests() -> TestSuite {
  describe("MCP stdio", [
    it(
      "launch with the configured executable, argument vector, run and actor",
      fn() {
        // Arrange
        let trace = new_subject()
        let events = new_subject()
        // Act
        let assert Ok(#(_, handle)) =
          open_files(fixture(Accept, trace), RunId(nil), actor(), events)
        let assert Opened(scope, _, _) = receive_forever(trace)
        let assert Launched(by, command, arguments, _) = receive_forever(trace)
        let actual = #(scope, by, command, arguments)
        let assert Ok(Nil) = close_files(handle)
        // Assert
        actual
        |> should
        |> be_equal(
          #(Scope("red", RunId(nil)), actor(), "mcp-files", ["/workspace"]),
        )
        |> or_fail_with(
          "Expected the stdio transport to launch with the configured executable, argument vector, run and actor",
        )
      },
    ),
    it(
      "return an unavailable sandbox without falling back to a host process",
      fn() {
        // Arrange
        let trace = new_subject()
        let events = new_subject()
        // Act
        let actual =
          open_files(fixture(Missing, trace), RunId(nil), actor(), events)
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
          "Expected the stdio transport to return an unavailable sandbox without falling back to a host process",
        )
      },
    ),
    it("release the child resource on launch refusal", fn() {
      // Arrange
      let trace = new_subject()
      let events = new_subject()
      // Act
      let refusal =
        open_files(fixture(RejectLaunch, trace), RunId(nil), actor(), events)
      let assert Opened(_, _, child) = receive_forever(trace)
      let actual = #(
        refusal,
        receive_forever(trace),
        is_alive(child),
        receive_forever(events),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Failed(
          "Sandbox operation denied",
          cause(OperationDenied("launch")),
        )),
        Released,
        False,
        StdioStopped(Ok(Nil)),
      ))
      |> or_fail_with(
        "Expected the stdio transport to release the child resource on launch refusal",
      )
    }),
    it("preserve the launch refusal and the independent cleanup error", fn() {
      // Arrange
      let trace = new_subject()
      let events = new_subject()
      // Act
      let refusal =
        open_files(fixture(FailBoth, trace), RunId(nil), actor(), events)
      let actual = #(refusal, receive_forever(events))
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Failed(
          "Sandbox operation denied",
          cause(OperationDenied("launch")),
        )),
        StdioStopped(
          Error(Failed(
            "Sandbox cleanup failed",
            cause(CleanupFailed("workspace")),
          )),
        ),
      ))
      |> or_fail_with(
        "Expected the stdio transport to preserve the launch refusal and the independent cleanup error",
      )
    }),
    it("emit the JSON request followed by a single newline", fn() {
      // Arrange
      let server = start_server(Accept)
      // Act
      let pending = start_ping(server.session, IntegerId(5))
      let actual = receive_forever(server.trace)
      let assert Ok(Nil) = close_files(server.handle)
      let assert Error(_) = load_answer(pending)
      // Assert
      actual
      |> should
      |> be_equal(
        Wrote(<<"{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"ping\"}\n":utf8>>),
      )
      |> or_fail_with(
        "Expected the stdio transport to emit the JSON request followed by a single newline",
      )
    }),
    it("correlate a reply split inside a UTF-8 character", fn() {
      // Arrange
      let server = start_server(Accept)
      let pending = start_ping(server.session, IntegerId(5))
      let assert Wrote(_) = receive_forever(server.trace)
      // Act
      send(
        server.output,
        Stdout(<<
          "{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{\"data\":\"r":utf8,
          195,
        >>),
      )
      send(server.output, Stdout(<<>>))
      send(server.output, Stdout(<<169, "ussi\"}}\n":utf8>>))
      let actual = #(load_answer(pending), receive_forever(server.events))
      let assert Ok(Nil) = close_files(server.handle)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(from_list([#("data", string("réussi"))])),
        Received(Matched(IntegerId(5))),
      ))
      |> or_fail_with(
        "Expected the stdio transport to correlate a reply split inside a UTF-8 character",
      )
    }),
    it(
      "route coalesced replies in reverse order after a CRLF notification",
      fn() {
        // Arrange
        let server = start_server(Accept)
        let pending = start_ping(server.session, IntegerId(5))
        let assert Wrote(_) = receive_forever(server.trace)
        let second = start_ping(server.session, IntegerId(6))
        let assert Wrote(_) = receive_forever(server.trace)
        // Act
        send(
          server.output,
          Stdout(<<
            "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/message\"}\r\n{\"jsonrpc\":\"2.0\",\"id\":6,\"result\":{}}\n{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{}}\n":utf8,
          >>),
        )
        let actual = #(
          receive_forever(server.events),
          receive_forever(server.events),
          receive_forever(server.events),
          load_answer(pending),
          load_answer(second),
        )
        let assert Ok(Nil) = close_files(server.handle)
        // Assert
        actual
        |> should
        |> be_equal(#(
          Received(Notification("notifications/message", None)),
          Received(Matched(IntegerId(6))),
          Received(Matched(IntegerId(5))),
          Ok(new()),
          Ok(new()),
        ))
        |> or_fail_with(
          "Expected the stdio transport to route coalesced replies in reverse order after a CRLF notification",
        )
      },
    ),
    it("preserve an outstanding request after a malformed line", fn() {
      // Arrange
      let server = start_server(Accept)
      let pending = start_ping(server.session, IntegerId(5))
      let assert Wrote(_) = receive_forever(server.trace)
      // Act
      send(server.output, Stdout(<<"garbage\n":utf8>>))
      send(
        server.output,
        Stdout(<<"{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{}}\n":utf8>>),
      )
      let actual = #(receive_forever(server.events), load_answer(pending))
      let assert Ok(Nil) = close_files(server.handle)
      // Assert
      actual
      |> should
      |> be_equal(#(
        StdioFailed(Invalid(
          "Invalid MCP message",
          AgentError(None, None, McpFailed("files", InvalidDocument)),
        )),
        Ok(new()),
      ))
      |> or_fail_with(
        "Expected the stdio transport to preserve an outstanding request after a malformed line",
      )
    }),
    it("preserve an outstanding request after a non-UTF-8 line", fn() {
      // Arrange
      let server = start_server(Accept)
      let pending = start_ping(server.session, IntegerId(5))
      let assert Wrote(_) = receive_forever(server.trace)
      // Act
      send(server.output, Stdout(<<255, 10>>))
      send(
        server.output,
        Stdout(<<"{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{}}\n":utf8>>),
      )
      let actual = #(receive_forever(server.events), load_answer(pending))
      let assert Ok(Nil) = close_files(server.handle)
      // Assert
      actual
      |> should
      |> be_equal(#(
        StdioFailed(Invalid(
          "Invalid MCP message",
          AgentError(None, None, McpFailed("files", InvalidDocument)),
        )),
        Ok(new()),
      ))
      |> or_fail_with(
        "Expected the stdio transport to preserve an outstanding request after a non-UTF-8 line",
      )
    }),
    it(
      "preserve an outstanding request after a carriage return inside a line",
      fn() {
        // Arrange
        let server = start_server(Accept)
        let pending = start_ping(server.session, IntegerId(5))
        let assert Wrote(_) = receive_forever(server.trace)
        // Act
        send(
          server.output,
          Stdout(<<"{\"jsonrpc\":\r\"2.0\",\"id\":5,\"result\":{}}\n":utf8>>),
        )
        send(
          server.output,
          Stdout(<<"{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{}}\n":utf8>>),
        )
        let actual = #(receive_forever(server.events), load_answer(pending))
        let assert Ok(Nil) = close_files(server.handle)
        // Assert
        actual
        |> should
        |> be_equal(#(
          StdioFailed(Invalid(
            "Invalid MCP message",
            AgentError(None, None, McpFailed("files", InvalidDocument)),
          )),
          Ok(new()),
        ))
        |> or_fail_with(
          "Expected the stdio transport to preserve an outstanding request after a carriage return inside a line",
        )
      },
    ),
    it("preserve an outstanding request after a foreign reply ID", fn() {
      // Arrange
      let server = start_server(Accept)
      let pending = start_ping(server.session, IntegerId(5))
      let assert Wrote(_) = receive_forever(server.trace)
      // Act
      send(
        server.output,
        Stdout(<<"{\"jsonrpc\":\"2.0\",\"id\":77,\"result\":{}}\n":utf8>>),
      )
      send(
        server.output,
        Stdout(<<"{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{}}\n":utf8>>),
      )
      let actual = #(receive_forever(server.events), load_answer(pending))
      let assert Ok(Nil) = close_files(server.handle)
      // Assert
      actual
      |> should
      |> be_equal(#(
        StdioFailed(NotFound(
          "MCP request unavailable",
          AgentError(
            None,
            None,
            McpFailed("files", UnmatchedResponse(IntegerId(77))),
          ),
        )),
        Ok(new()),
      ))
      |> or_fail_with(
        "Expected the stdio transport to preserve an outstanding request after a foreign reply ID",
      )
    }),
    it("release the child before acknowledging an explicit stop", fn() {
      // Arrange
      let server = start_server(Accept)
      let pending = start_ping(server.session, IntegerId(5))
      let assert Wrote(_) = receive_forever(server.trace)
      // Act
      let closed = close_files(server.handle)
      let actual = #(
        closed,
        receive_forever(server.trace),
        is_alive(server.child),
        receive_forever(server.events),
        load_answer(pending),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Nil),
        Released,
        False,
        StdioStopped(Ok(Nil)),
        Error(Unavailable(
          "MCP connection closed",
          AgentError(None, None, McpFailed("files", ConnectionLost)),
        )),
      ))
      |> or_fail_with(
        "Expected the stdio transport to release the child before acknowledging an explicit stop",
      )
    }),
    it("close the session on end of stdout without a partial line", fn() {
      // Arrange
      let server = start_server(Accept)
      let pending = start_ping(server.session, IntegerId(5))
      let assert Wrote(_) = receive_forever(server.trace)
      // Act
      send(server.output, ChildClosed)
      let actual = #(
        receive_forever(server.events),
        load_answer(pending),
        is_alive(server.child),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        StdioStopped(Ok(Nil)),
        Error(Unavailable(
          "MCP connection closed",
          AgentError(None, None, McpFailed("files", ConnectionLost)),
        )),
        False,
      ))
      |> or_fail_with(
        "Expected the stdio transport to close the session on end of stdout without a partial line",
      )
    }),
    it("report an unfinished document at end of stdout", fn() {
      // Arrange
      let server = start_server(Accept)
      let pending = start_ping(server.session, IntegerId(5))
      let assert Wrote(_) = receive_forever(server.trace)
      // Act
      send(
        server.output,
        Stdout(<<"{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{}}":utf8>>),
      )
      send(server.output, ChildClosed)
      let actual = #(
        receive_forever(server.events),
        receive_forever(server.events),
        load_answer(pending),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        StdioFailed(Invalid(
          "Unfinished MCP line",
          AgentError(None, None, McpFailed("files", UnfinishedLine)),
        )),
        StdioStopped(Ok(Nil)),
        Error(Unavailable(
          "MCP connection closed",
          AgentError(None, None, McpFailed("files", ConnectionLost)),
        )),
      ))
      |> or_fail_with(
        "Expected the stdio transport to report an unfinished document at end of stdout",
      )
    }),
    it("stop on input that is not a byte stream", fn() {
      // Arrange
      let server = start_server(Accept)
      // Act
      send(server.output, Stdout(<<1:size(1)>>))
      let actual = #(
        receive_forever(server.events),
        receive_forever(server.events),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        StdioFailed(Invalid(
          "Invalid MCP message",
          AgentError(None, None, McpFailed("files", InvalidDocument)),
        )),
        StdioStopped(Ok(Nil)),
      ))
      |> or_fail_with(
        "Expected the stdio transport to stop on input that is not a byte stream",
      )
    }),
    it("retain the backend read failure through teardown", fn() {
      // Arrange
      let server = start_server(Accept)
      // Act
      send(server.output, ChildFailed(OperationFailed("stdout")))
      let actual = #(
        receive_forever(server.events),
        receive_forever(server.events),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        StdioFailed(Failed(
          "Sandbox operation failed",
          cause(OperationFailed("stdout")),
        )),
        StdioStopped(Ok(Nil)),
      ))
      |> or_fail_with(
        "Expected the stdio transport to retain the backend read failure through teardown",
      )
    }),
    it("stop after a write loses authorization", fn() {
      // Arrange
      let server = start_server(RejectWrite)
      // Act
      let pending = start_ping(server.session, IntegerId(5))
      let actual = #(
        receive_forever(server.events),
        receive_forever(server.events),
        load_answer(pending),
        receive_forever(server.trace),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        StdioFailed(Failed(
          "Sandbox operation denied",
          cause(OperationDenied("write")),
        )),
        StdioStopped(Ok(Nil)),
        Error(Unavailable(
          "MCP connection closed",
          AgentError(None, None, McpFailed("files", ConnectionLost)),
        )),
        Released,
      ))
      |> or_fail_with(
        "Expected the stdio transport to stop after a write loses authorization",
      )
    }),
    it("reap a blocked write before returning from shutdown", fn() {
      // Arrange
      let server = start_server(BlockWrite)
      let pending = start_ping(server.session, IntegerId(5))
      let assert Blocked(worker) = receive_forever(server.trace)
      // Act
      let closed = close_files(server.handle)
      let actual = #(
        closed,
        is_alive(worker),
        is_alive(server.child),
        load_answer(pending),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Nil),
        False,
        False,
        Error(Unavailable(
          "MCP connection closed",
          AgentError(None, None, McpFailed("files", ConnectionLost)),
        )),
      ))
      |> or_fail_with(
        "Expected the stdio transport to reap a blocked write before returning from shutdown",
      )
    }),
    it(
      "report an explicit cleanup failure to both the owner and the observer",
      fn() {
        // Arrange
        let server = start_server(FailCleanup)
        // Act
        let closed = close_files(server.handle)
        let actual = #(closed, receive_forever(server.events))
        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(Failed(
            "Sandbox cleanup failed",
            cause(CleanupFailed("workspace")),
          )),
          StdioStopped(
            Error(Failed(
              "Sandbox cleanup failed",
              cause(CleanupFailed("workspace")),
            )),
          ),
        ))
        |> or_fail_with(
          "Expected the stdio transport to report an explicit cleanup failure to both the owner and the observer",
        )
      },
    ),
    it("report a lost sandbox while the child is idle", fn() {
      // Arrange
      let server = start_server(Accept)
      // Act
      kill(server.backend)
      let actual = #(
        receive_forever(server.events),
        receive_forever(server.events),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        SandboxLost(Killed),
        StdioStopped(
          Error(Unavailable(
            "Sandbox session interrupted",
            cause(SandboxInterrupted(None)),
          )),
        ),
      ))
      |> or_fail_with(
        "Expected the stdio transport to report a lost sandbox while the child is idle",
      )
    }),
    it("close the resource on owner loss after launch", fn() {
      // Arrange
      let trace = new_subject()
      let events = new_subject()
      let owner = spawn_unlinked(fn() { run_owner(Accept, events, trace) })
      let assert Opened(_, _, child) = receive_forever(trace)
      let assert Launched(..) = receive_forever(trace)
      let assert Ready = receive_forever(trace)
      // Act
      kill(owner)
      let actual = #(
        receive_forever(events),
        receive_forever(trace),
        is_alive(child),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(StdioStopped(Ok(Nil)), Released, False))
      |> or_fail_with(
        "Expected the stdio transport to close the resource on owner loss after launch",
      )
    }),
    it("close the resource on owner loss during a blocked launch", fn() {
      // Arrange
      let trace = new_subject()
      let events = new_subject()
      let owner = spawn_unlinked(fn() { run_owner(BlockLaunch, events, trace) })
      let assert Opened(_, _, child) = receive_forever(trace)
      let assert Blocked(_) = receive_forever(trace)
      // Act
      kill(owner)
      let actual = #(
        receive_forever(events),
        receive_forever(trace),
        is_alive(child),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(StdioStopped(Ok(Nil)), Released, False))
      |> or_fail_with(
        "Expected the stdio transport to close the resource on owner loss during a blocked launch",
      )
    }),
  ])
}

fn open(settings: Settings, scope: Scope) -> Result(Resource, SandboxFailure) {
  case settings.behavior {
    Missing -> Error(BackendUnavailable("offline"))
    _ -> {
      let ready = new_subject()
      let child = spawn(fn() { start_child(ready, settings.trace) })
      let commands = receive_forever(ready)
      send(settings.trace, Opened(scope, self(), child))
      Ok(Resource(settings, child, commands))
    }
  }
}

fn start_child(
  ready: Subject(Subject(ChildCommand)),
  trace: Subject(Trace),
) -> Nil {
  let commands = new_subject()
  send(ready, commands)
  run_child(commands, trace)
}

fn run_child(commands: Subject(ChildCommand), trace: Subject(Trace)) -> Nil {
  case receive_forever(commands) {
    Record(bytes) -> {
      send(trace, Wrote(bytes))
      run_child(commands, trace)
    }
    Close -> Nil
  }
}

fn authorize(
  behavior: Behavior,
  operation: StdioOperation,
) -> Result(Nil, SandboxFailure) {
  case behavior, operation {
    RejectLaunch, Launch(..) | FailBoth, Launch(..) ->
      Error(OperationDenied("launch"))
    RejectWrite, WriteLine(_) -> Error(OperationDenied("write"))
    _, _ -> Ok(Nil)
  }
}

fn execute(
  resource: Resource,
  actor: Actor,
  operation: StdioOperation,
) -> Result(Nil, SandboxFailure) {
  case resource.settings.behavior, operation {
    BlockLaunch, Launch(..) | BlockWrite, WriteLine(_) ->
      block_operation(resource.settings.trace)
    _, Launch(command, arguments, output) ->
      record_launch(resource.settings.trace, actor, command, arguments, output)
    _, WriteLine(bytes) -> write_line(resource.commands, bytes)
  }
}

fn block_operation(trace: Subject(Trace)) -> Result(Nil, SandboxFailure) {
  send(trace, Blocked(self()))
  receive_forever(new_subject())
}

fn record_launch(
  trace: Subject(Trace),
  actor: Actor,
  command: String,
  arguments: List(String),
  output: Subject(ChildOutput),
) -> Result(Nil, SandboxFailure) {
  send(trace, Launched(actor, command, arguments, output))
  Ok(Nil)
}

fn write_line(
  commands: Subject(ChildCommand),
  bytes: BitArray,
) -> Result(Nil, SandboxFailure) {
  send(commands, Record(bytes))
  Ok(Nil)
}

fn close(resource: Resource) -> Result(Nil, SandboxFailure) {
  let down =
    new_selector() |> select_specific_monitor(monitor(resource.child), identity)
  send(resource.commands, Close)
  let _closed = selector_receive_forever(down)
  send(resource.settings.trace, Released)
  case resource.settings.behavior {
    FailCleanup | FailBoth -> Error(CleanupFailed("workspace"))
    _ -> Ok(Nil)
  }
}

fn actor() -> Actor {
  Actor(ForPerson(Principal("lee", "red", [])), [])
}

fn fixture(
  behavior: Behavior,
  trace: Subject(Trace),
) -> Sandbox(Settings, Resource, StdioOperation, Nil) {
  Sandbox(
    Settings(behavior, trace),
    open,
    fn(_, _, operation) { authorize(behavior, operation) },
    execute,
    close,
  )
}

fn start_server(behavior: Behavior) -> Started {
  let trace = new_subject()
  let events = new_subject()
  let assert Ok(#(session, handle)) =
    open_files(fixture(behavior, trace), RunId(nil), actor(), events)
  let assert Opened(_, backend, child) = receive_forever(trace)
  let assert Launched(_, _, _, output) = receive_forever(trace)
  Started(session, handle, events, trace, output, child, backend)
}

fn load_answer(pending: Pending) -> Answer {
  let answer = selector_receive_forever(pending.replies)
  demonitor_process(pending.watch)
  answer
}

fn cause(reason: SandboxFailure) -> AgentError {
  AgentError(Some(RunId(nil)), None, SandboxFailed(reason))
}

fn run_owner(
  behavior: Behavior,
  events: Subject(StdioEvent),
  trace: Subject(Trace),
) -> Nil {
  let assert Ok(_) =
    open_files(fixture(behavior, trace), RunId(nil), actor(), events)
  send(trace, Ready)
  receive_forever(new_subject())
}
