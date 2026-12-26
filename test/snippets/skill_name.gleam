import dream_agent/error.{type AgentError}
import dream_agent/skill.{type SkillMetadata, validate_skill_name}
import dream_errors.{type Error}

pub fn check_folder(
  metadata: SkillMetadata,
  folder: String,
) -> Result(Nil, Error(AgentError)) {
  validate_skill_name(metadata, folder: folder)
}
