import dream_agent/error.{type AgentError}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolOutput, type ToolReply, build_call,
  run_prepared,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn prepared_tool(
  operation: Tool(services),
  admit: fn() -> Result(ToolCall, Error(AgentError)),
  services: services,
  arguments raw: String,
) -> Result(ToolReply(ToolOutput), Error(AgentError)) {
  use input <- try(build_call(operation, arguments: raw))
  use call <- try(admit())
  Ok(run_prepared(input, call, services))
}
