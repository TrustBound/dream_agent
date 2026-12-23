import dream_agent/config.{type Pin, type Registry, find_tools}
import dream_agent/error.{type AgentError}
import dream_agent/tool.{type Tool}
import dream_errors.{type Error}

pub fn pinned_tools(
  pin: Pin,
  registry: Registry(services),
) -> Result(List(Tool(services)), Error(AgentError)) {
  find_tools(pin, registry)
}
