import dream_agent/hook.{
  type BeforeTool, type HookDeadline, type HookOutcome, type HookTask,
  type ToolRequest, run_before_tool, run_hook_task, stop_hook_task,
}

pub fn timed_tool_check(
  request: ToolRequest,
  check: fn(ToolRequest, services) -> BeforeTool,
  services: services,
  deadline: HookDeadline,
) -> HookOutcome(BeforeTool) {
  run_hook_task(#(request, check, services), check_tool, deadline:)
}

pub fn expire_check(task: HookTask) -> Nil {
  stop_hook_task(task)
}

fn check_tool(input) {
  let #(request, check, services) = input
  run_before_tool(request, check, services:)
}
