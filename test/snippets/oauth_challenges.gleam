import dream_agent/error.{type AgentError}
import dream_agent/oauth.{type Challenge, parse_challenges}
import dream_errors.{type Error}

pub fn read_challenges(
  headers: List(String),
  server: String,
) -> Result(List(Challenge), Error(AgentError)) {
  parse_challenges(headers, server:)
}
