import dream_agent/access.{type ToolBinding}
import dream_agent/authorization.{
  type ToolDecision, type ToolPolicy, authorize_tool,
}
import dream_agent/tool.{type ToolCall}
import gleam/json.{type Json}

pub fn authorize_input(
  binding: ToolBinding(services),
  policy: ToolPolicy(context),
  context: context,
  call: ToolCall,
  arguments: Json,
) -> ToolDecision {
  authorize_tool(binding, policy, context, call:, arguments:)
}
