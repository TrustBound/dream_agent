import dream_agent/agent.{type Agent, add_tool, get_tools}
import dream_agent/tool.{type Tool}

pub fn equipped(
  definition: Agent(services, input, output),
  action: Tool(services),
) -> List(Tool(services)) {
  definition |> add_tool(action) |> get_tools
}
