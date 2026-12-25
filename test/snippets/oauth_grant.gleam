import dream_agent/error.{type AgentError}
import dream_agent/oauth.{
  type Binding, type CredentialBinding, type TokenResponse,
  validate_credential_binding,
}
import dream_errors.{type Error}

pub fn check_grant(
  grant: CredentialBinding,
  current: Binding,
  response: TokenResponse,
) -> Result(Nil, Error(AgentError)) {
  validate_credential_binding(grant, current:, response:)
}
