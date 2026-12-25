import dream_agent/error.{type AgentError}
import dream_agent/skill.{type SkillEntry, type SkillLoader, load_skills}
import dream_errors.{type Error}

pub fn read_catalogue(
  folder: String,
  loader: SkillLoader(snapshot),
) -> Result(List(SkillEntry), Error(AgentError)) {
  load_skills(folder:, using: loader)
}
