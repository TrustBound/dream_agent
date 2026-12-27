import dream_access.{type AudienceAccess}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type StateRecord, load_provider_state}
import dream_agent/provider.{type ModelRequest, type ProviderState}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn authorized_state(
  previous: ProviderState,
  destination: ModelRequest,
  audience: AudienceAccess,
  read: fn(ProviderState, AudienceAccess) ->
    Result(Option(StateRecord), Error(AgentError)),
) -> Result(Option(ProviderState), Error(AgentError)) {
  load_provider_state(previous, destination:, for: audience, read:)
}
