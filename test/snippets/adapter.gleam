import dream_agent/failure.{type ProviderFailure, CredentialsRejected}
import dream_agent/provider.{
  type Capabilities, type ModelEvent, type ModelRequest, type ModelResponse,
  type Provider, type ProviderSettings, Capabilities, create_settings,
  get_capabilities, provider,
}
import gleam/erlang/process.{type Subject}

pub fn adapter() -> Provider {
  provider(
    name: "example",
    settings: create_settings(),
    send: send_request,
    describe: features,
  )
}

pub fn capabilities() -> Capabilities {
  get_capabilities(adapter(), "example-model")
}

fn features(_model_id: String) -> Capabilities {
  Capabilities(
    context_tokens: 8192,
    forced_tool_use: False,
    structured_output: True,
    automatic_cache: False,
    server_compaction: False,
    holds_state: False,
  )
}

fn send_request(
  _settings: ProviderSettings,
  _request: ModelRequest,
  _events: Subject(ModelEvent),
) -> Result(ModelResponse, ProviderFailure) {
  Error(CredentialsRejected)
}
