import dream_agent/error.{type AgentError}
import dream_agent/skill.{parse_frontmatter}
import dream_errors.{type Error}
import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}

pub fn read_header(
  text: String,
) -> Result(Dict(String, Dynamic), Error(AgentError)) {
  parse_frontmatter(text)
}
