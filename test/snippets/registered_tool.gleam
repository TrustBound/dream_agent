import dream_agent/access.{
  type ToolBinding, create_tool_binding, create_tool_ref, get_tool, get_tool_id,
  get_tool_ref,
}
import dream_agent/tool.{type Tool, type ToolContract, get_contract}
import dream_uuid.{type Uuid}

pub fn register_tool(
  operation: Tool(services),
  stored_id: Uuid,
) -> ToolBinding(services) {
  create_tool_binding(operation, reference: create_tool_ref(stored_id))
}

pub fn inspect_tool(binding: ToolBinding(services)) -> #(Uuid, ToolContract) {
  #(get_tool_id(get_tool_ref(binding)), get_contract(get_tool(binding)))
}
