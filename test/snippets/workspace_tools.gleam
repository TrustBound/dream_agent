import dream_agent/sandbox.{
  type WorkspaceAccess, create_file_tools, create_shell_tool,
}
import dream_agent/tool.{type Tool}

pub fn workspace_tools(
  access: WorkspaceAccess(services),
) -> List(Tool(services)) {
  [create_shell_tool(access), ..create_file_tools(access)]
}
