import dream_agent/error.{type AgentError}
import dream_agent/provider.{type ToolDefinition}
import dream_agent/tool.{type Tool, get_definition}
import dream_errors.{type Error}

pub fn advertisement(
  operation: Tool(services),
) -> Result(ToolDefinition, Error(AgentError)) {
  get_definition(operation)
}
