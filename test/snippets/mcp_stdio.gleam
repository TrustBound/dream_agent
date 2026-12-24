import dream_access.{type Actor}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RunId}
import dream_agent/mcp.{
  type Session, type Stdio, type StdioEvent, type StdioOperation, start_stdio,
  stdio_server, stop_stdio,
}
import dream_agent/sandbox.{type Sandbox}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn open_files(
  backend: Sandbox(settings, resource, StdioOperation, Nil),
  run: RunId,
  actor: Actor,
  events: Subject(StdioEvent),
) -> Result(#(Session, Stdio), Error(AgentError)) {
  stdio_server(
    name: "files",
    command: "mcp-files",
    arguments: ["/workspace"],
    inside: backend,
  )
  |> start_stdio(run: run, by: actor, events: events)
}

pub fn close_files(handle: Stdio) -> Result(Nil, Error(AgentError)) {
  stop_stdio(handle)
}
