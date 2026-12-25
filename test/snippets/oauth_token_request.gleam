import dream_agent/error.{type AgentError}
import dream_agent/oauth.{
  type AuthorizationCode, type Binding, type StoredVerifier, type TokenRequest,
  build_token_request,
}
import dream_errors.{type Error}

pub fn prepare_exchange(
  current: Binding,
  proof: StoredVerifier,
  code: AuthorizationCode,
) -> Result(TokenRequest, Error(AgentError)) {
  build_token_request(proof, current:, code:)
}
