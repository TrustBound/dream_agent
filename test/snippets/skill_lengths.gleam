import dream_agent/error.{type AgentError}
import dream_agent/skill.{type SkillMetadata, validate_skill_lengths}
import dream_errors.{type Error}
import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}

pub fn portable_fields(
  fields: Dict(String, Dynamic),
) -> Result(SkillMetadata, Error(AgentError)) {
  validate_skill_lengths(fields)
}
