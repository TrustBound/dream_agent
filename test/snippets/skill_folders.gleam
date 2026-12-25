import dream_agent/error.{type AgentError}
import dream_agent/skill.{
  type SkillEntry, type SkillFolder, create_skill_loader, load_skills,
}
import dream_errors.{type Error}
import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}

pub fn read_folders(
  root: String,
  snapshot: snapshot,
  folders: fn(snapshot, String) ->
    Result(List(SkillFolder(file)), Error(AgentError)),
  read: fn(snapshot, file) -> Result(String, Error(AgentError)),
  decode: fn(String) -> Result(Dict(String, Dynamic), Error(AgentError)),
) -> Result(List(SkillEntry), Error(AgentError)) {
  let loader = create_skill_loader(snapshot, folders:, read:, decode:)
  load_skills(folder: root, using: loader)
}
