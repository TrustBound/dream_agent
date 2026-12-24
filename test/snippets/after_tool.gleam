import dream_agent/hook.{type AfterTool, type HookOutcome, run_after_tool}
import dream_agent/message.{type ToolResult}

pub fn check_after_tool(
  subject: ToolResult,
  check: fn(ToolResult, services) -> AfterTool,
  services: services,
) -> HookOutcome(ToolResult) {
  run_after_tool(subject, check, services:)
}
