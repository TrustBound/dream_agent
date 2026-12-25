import dream_agent/skill.{type Skill, create_skill_tools}
import dream_agent/tool.{type Tool, type ToolCall, type ToolFailure}
import gleam/dict.{type Dict}

pub fn skill_resources(
  load: fn(ToolCall, services) -> Result(Dict(String, Skill), ToolFailure),
) -> List(Tool(services)) {
  create_skill_tools(load)
}
