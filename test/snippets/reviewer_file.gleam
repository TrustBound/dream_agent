import dream_agent/agent.{type AgentFile, load_agent_file}
import dream_agent/error.{type AgentError}
import dream_agent/provider.{type Model}
import dream_agent/skill.{parse_frontmatter}
import dream_agent/tool.{type Tool}
import dream_errors.{type Error}
import gleam/dict.{type Dict}

pub fn reviewer(
  read: fn(String) -> Result(String, Error(AgentError)),
  models: Dict(String, Model),
  offered: Dict(String, Tool(services)),
) -> Result(AgentFile(services), Error(AgentError)) {
  load_agent_file(
    "reviewer",
    read:,
    decode: parse_frontmatter,
    models:,
    tools: offered,
  )
}
