import dream_agent/hook.{
  type BeforeTool, type HookOutcome, type ToolRequest, run_before_tool,
}

pub fn check_before_tool(
  subject: ToolRequest,
  check: fn(ToolRequest, services) -> BeforeTool,
  services: services,
) -> HookOutcome(BeforeTool) {
  run_before_tool(subject, check, services:)
}
