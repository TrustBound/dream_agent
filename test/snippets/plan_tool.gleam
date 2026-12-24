import dream_access.{type Approval}
import dream_agent/tool.{
  type Tool, type ToolPurpose, create_plan_tool, get_purpose,
}

pub fn plan_tool(reviewer: Approval) -> Tool(services) {
  create_plan_tool(reviewer)
}

pub fn inspect_tool(operation: Tool(services)) -> ToolPurpose {
  get_purpose(operation)
}
