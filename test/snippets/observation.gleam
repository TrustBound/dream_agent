import dream_agent/action.{type ActionRef, type Lookup, type LookupContext}
import dream_agent/tool.{type Tool, type ToolReply, run_lookup}

pub fn observation(
  operation: Tool(services),
  action: ActionRef,
  context: LookupContext,
  services: services,
) -> ToolReply(Lookup) {
  run_lookup(operation, action, context, services)
}
