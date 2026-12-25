//// Verify public tool bindings without running model commands on the host.

import dream_agent/failure.{OperationDenied}
import dream_agent/identity.{RunId}
import dream_agent/sandbox.{
  type Session, type WorkspaceRequest, EditFile, FindFiles, ReadFile, Sandbox,
  Scope, SearchFiles, Shell, WorkspaceRequest, WriteFile, create_shell_tool,
  start_session, stop_session,
}
import dream_agent/tool.{
  type ToolCall, type ToolFailure, Rejected, Returned, ToolCall, ToolFailure,
  get_contract, get_definition, run_tool, text_output,
}
import dream_agent/tool_test.{original_call}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/list.{map}
import snippets/workspace_tools.{workspace_tools}

pub fn tests() -> TestSuite {
  describe("Workspace tools", [
    it("declare only file reads and searches as read-only", fn() {
      // Arrange
      let tools = workspace_tools(resolve)
      // Act
      let actual =
        map(tools, fn(item) {
          let assert Ok(definition) = get_definition(item)
          #(definition.name, get_contract(item).read_only)
        })
      // Assert
      actual
      |> should
      |> be_equal([
        #("shell", False),
        #("read_file", True),
        #("write_file", False),
        #("edit_file", False),
        #("find_files", True),
        #("search_files", True),
      ])
      |> or_fail_with(
        "Expected only reads and searches to be eligible for parallel execution",
      )
    }),
    it("pass the exact call and typed arguments to the selected session", fn() {
      // Arrange
      let seen = new_subject()
      let session = fixture(seen)
      let call = original_call()
      let assert [shell, read, write, edit, find, search] =
        workspace_tools(resolve)
      let requests = [
        #(shell, "{\"command\":\"pwd\"}"),
        #(read, "{\"path\":\"a\"}"),
        #(write, "{\"path\":\"b\",\"content\":\"text\"}"),
        #(edit, "{\"path\":\"b\",\"before\":\"old\",\"after\":\"new\"}"),
        #(find, "{\"path\":\"dir\",\"pattern\":\"*.md\"}"),
        #(search, "{\"path\":\"dir\",\"query\":\"needle\"}"),
      ]
      // Act
      let actual =
        map(requests, fn(pair) {
          let assert Ok(Returned(output)) =
            run_tool(pair.0, call, session, arguments: pair.1)
          #(output, receive_forever(seen))
        })
      let assert Ok(Nil) = stop_session(session)
      // Assert
      actual
      |> should
      |> be_equal(
        map(
          [
            Shell("pwd"),
            ReadFile("a"),
            WriteFile("b", "text"),
            EditFile("b", "old", "new"),
            FindFiles("dir", "*.md"),
            SearchFiles("dir", "needle"),
          ],
          fn(op) { #(text_output("checked"), WorkspaceRequest(call, op)) },
        ),
      )
      |> or_fail_with(
        "Expected the complete trusted invocation and decoded operation",
      )
    }),
    it(
      "withhold backend diagnostics and reject a different run before execution",
      fn() {
        // Arrange
        let seen = new_subject()
        let session = fixture(seen)
        let call = original_call()
        let assert [_, read, ..] = workspace_tools(resolve)
        let command = create_shell_tool(resolve)
        // Act
        let denied =
          run_tool(read, call, session, arguments: "{\"path\":\"../private\"}")
        let wrong =
          run_tool(
            command,
            ToolCall(..call, run_id: RunId(max)),
            session,
            arguments: "{\"command\":\"pwd\"}",
          )
        let assert Ok(Returned(_)) =
          run_tool(
            command,
            call,
            session,
            arguments: "{\"command\":\"allowed\"}",
          )
        let first = receive_forever(seen)
        let assert Ok(Nil) = stop_session(session)
        // Assert
        #(denied, wrong, first)
        |> should
        |> be_equal(#(
          Ok(Rejected(ToolFailure("Sandbox operation denied"))),
          Ok(Rejected(ToolFailure("Sandbox scope changed"))),
          WorkspaceRequest(call, Shell("allowed")),
        ))
        |> or_fail_with(
          "Expected only the authorized call to reach the executor",
        )
      },
    ),
  ])
}

fn resolve(
  _call: ToolCall,
  session: Session(WorkspaceRequest, String),
) -> Result(Session(WorkspaceRequest, String), ToolFailure) {
  Ok(session)
}

fn fixture(
  seen: Subject(WorkspaceRequest),
) -> Session(WorkspaceRequest, String) {
  let backend =
    Sandbox(
      settings: seen,
      open: fn(events, _) { Ok(events) },
      authorize: fn(_, _, request: WorkspaceRequest) {
        case request.operation {
          ReadFile("../private") -> Error(OperationDenied("private detail"))
          _ -> Ok(Nil)
        }
      },
      execute: fn(events, _, request) {
        send(events, request)
        Ok("checked")
      },
      close: fn(_) { Ok(Nil) },
    )
  let assert Ok(session) =
    start_session(backend, scope: Scope("company", original_call().run_id))
  session
}
