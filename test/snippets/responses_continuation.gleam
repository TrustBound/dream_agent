import dream_agent/failure.{type ProviderFailure}
import dream_agent/openai.{
  type PendingCall, ContinueConversation, create_request, serialize_request,
}
import dream_agent/provider.{type ModelRequest}

pub fn responses_continuation(
  input: ModelRequest,
  sources: List(String),
  pending: List(PendingCall),
) -> Result(String, ProviderFailure) {
  input
  |> create_request(ContinueConversation(sources, pending))
  |> serialize_request
}
