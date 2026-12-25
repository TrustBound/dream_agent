import dream_agent/access.{type ToolBinding, type ToolRef}
import dream_agent/error.{type AgentError}
import dream_agent/skill.{type SkillEntry, find_skill_tools}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn declared_tools(
  entry: SkillEntry,
  offered: List(ToolBinding(services)),
  resolve: fn(SkillEntry, String) -> Result(ToolRef, Error(AgentError)),
) -> Result(Option(List(ToolBinding(services))), Error(AgentError)) {
  find_skill_tools(entry, offered, resolve:)
}
