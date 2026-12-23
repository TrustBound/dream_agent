import dream_agent/error.{type AgentError}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolOutput, type ToolReply, run_tool,
}
import dream_errors.{type Error}

pub fn invocation(
  operation: Tool(services),
  call: ToolCall,
  services: services,
  input: String,
) -> Result(ToolReply(ToolOutput), Error(AgentError)) {
  run_tool(operation, call, services, arguments: input)
}
