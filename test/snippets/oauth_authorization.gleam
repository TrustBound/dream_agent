import dream_agent/error.{type AgentError}
import dream_agent/oauth.{
  type BrowserState, type CodeVerifier, type Pending, build_authorization_fields,
}
import dream_errors.{type Error}

pub fn authorization_fields(
  pending: Pending,
  state: BrowserState,
  verifier: CodeVerifier,
) -> Result(List(#(String, String)), Error(AgentError)) {
  build_authorization_fields(pending, state:, verifier:)
}
