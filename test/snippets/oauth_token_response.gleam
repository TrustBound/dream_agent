import dream_agent/error.{type AgentError}
import dream_agent/oauth.{type TokenResponse, parse_token_response}
import dream_errors.{type Error}

pub fn decode_grant(
  body: String,
  server: String,
) -> Result(TokenResponse, Error(AgentError)) {
  parse_token_response(body, server:)
}
