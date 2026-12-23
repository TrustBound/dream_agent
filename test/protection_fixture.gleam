//// Exercise a harness that emits complete authorized fields to its sinks.
//// Use synthetic values. The database test consumes only the filtered JSON.

import dream_agent/config.{type Registry}
import dream_agent/error.{type AgentError, AgentError, format_error}
import dream_agent/failure.{type ProviderFailure, CredentialsRejected}
import dream_agent/outcome.{RecordingMismatch}
import dream_agent/provider.{
  type Capabilities, type ModelEvent, type ModelRequest, type ModelResponse,
  type Provider, type ProviderSettings, add_secret_header, create_settings,
  provider,
}
import gleam/erlang/process.{type Subject}
import gleam/io.{println}
import gleam/json.{object, string, to_string}
import gleam/option.{None, Some}
import snippets/adapter.{capabilities}
import snippets/protected_registry.{protected_registry, protected_text}

pub const marker = "private-text-41b9e"

pub fn adapter() -> Provider {
  let settings =
    create_settings()
    |> add_secret_header("x-api-key", "key-91d")
    |> add_secret_header("x-api-key", "key-84c")
    |> add_secret_header("aUtHoRiZaTiON", "Bearer token-2f4")
    |> add_secret_header("Authorization", "plain-86c")
    |> add_secret_header("Proxy-Authorization", "Basic proxy-5ad")
  provider(name: "private", settings:, send: send_request, describe: features)
}

pub fn registry() -> Registry(Nil) {
  let assert Ok(scope) = protected_registry(adapter(), marker)
  scope
}

pub fn outcome_error() -> AgentError {
  AgentError(None, Some(marker), RecordingMismatch(marker, "key-91d"))
}

pub fn payload(outcome: Result(String, AgentError)) -> String {
  let filter = registry()
  let status = case outcome {
    Ok(value) -> value
    Error(reason) -> format_error(reason)
  }
  let detail = "caller " <> marker <> " key-91d token-2f4"
  object([
    #("status", string(protected_text(status, filter))),
    #("detail", string(protected_text(detail, filter))),
    #("adjacent", string("preserved")),
  ])
  |> to_string
}

pub fn main() -> Nil {
  payload(Ok("done " <> marker)) |> println
  payload(Error(outcome_error())) |> println
}

fn send_request(
  _settings: ProviderSettings,
  _request: ModelRequest,
  _events: Subject(ModelEvent),
) -> Result(ModelResponse, ProviderFailure) {
  Error(CredentialsRejected)
}

fn features(_id: String) -> Capabilities {
  capabilities()
}
