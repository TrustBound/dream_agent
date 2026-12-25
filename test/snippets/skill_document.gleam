import dream_agent/error.{type AgentError}
import dream_agent/skill.{type SkillDocument, parse_skill_document}
import dream_errors.{type Error}

pub fn skill_document(
  source: String,
) -> Result(SkillDocument, Error(AgentError)) {
  parse_skill_document(source)
}
