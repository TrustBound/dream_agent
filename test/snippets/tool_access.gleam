import dream_access.{
  type Actor, type Rules, type Verdict, Action, authorize_action,
}
import dream_agent/access.{
  type Operation, type ToolBinding, CallTool, get_tool_ref,
}
import gleam/option.{None}

pub fn tool_access(
  binding: ToolBinding(services),
  rules: Rules(Operation),
  actor: Actor,
  organization: String,
) -> Verdict {
  let operation = CallTool(get_tool_ref(binding))
  authorize_action(rules, actor, Action(operation, organization, None))
}
