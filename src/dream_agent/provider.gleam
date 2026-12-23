//// The adapter boundary. Keep settings and raw model events private. Supply
//// an authorized context, an explicit request identity and the provider's
//// own capabilities. This module schedules no work and makes no policy choices.

import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  type ProviderFailure, ProviderMismatch, StateMismatch,
}
import dream_agent/message.{type AssistantPart, type Message}
import dream_agent/outcome.{ProviderFailed}
import dream_agent/usage.{type Usage}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}
import gleam/json.{type Json}
import gleam/list.{reverse}
import gleam/option.{type Option, None, Some}
import gleam/time/timestamp.{type Timestamp}

/// A named integration with separate configuration and adapter callbacks.
pub opaque type Provider {
  /// Use named functions and pass secrets only in the settings.
  Provider(
    name: String,
    settings: ProviderSettings,
    send: fn(ProviderSettings, ModelRequest, Subject(ModelEvent)) ->
      Result(ModelResponse, ProviderFailure),
    describe: fn(String) -> Capabilities,
  )
}

/// Connection details for trusted adapter code. Never record these settings.
pub opaque type ProviderSettings {
  /// Preserve individual header values, including repeated names.
  ProviderSettings(
    base_url: Option(String),
    secret_headers: List(#(String, String)),
  )
}

/// A specific provider model and its adapter-specific options.
pub type Model {
  /// Both the provider and the model ID contribute to model identity.
  Model(provider: String, id: String, options: ModelOptions)
}

/// Opaque wire options interpreted by the selected adapter.
pub type ModelOptions {
  /// Keep credentials in ProviderSettings.
  ModelOptions(values: List(#(String, Json)))
}

/// Ordered instruction blocks allow an adapter to identify stable prefixes.
pub type InstructionBlock {
  /// Instructions that can be reused for this definition.
  StableInstructions(text: String)
  /// Instructions specific to the current request.
  CurrentInstructions(text: String)
}

/// A callable interface advertised to the model. It conveys no authority.
pub type ToolDefinition {
  /// The input is the tool's JSON Schema.
  ToolDefinition(name: String, description: String, input: Json)
}

/// A provider-neutral effort request selected by the caller.
pub type Effort {
  /// Ask for low effort.
  LowEffort
  /// Ask for medium effort.
  MediumEffort
  /// Ask for high effort.
  HighEffort
  /// Ask for maximum effort.
  MaximumEffort
}

/// Cache intent. The adapter translates it to its provider's supported form.
pub type CachePolicy {
  /// No explicit cache marks.
  NoCache
  /// Ask for short-lived reuse.
  ShortCache
  /// Ask for longer-lived reuse.
  LongCache
}

/// The requested server-side context features.
pub type ServerContext {
  /// Each feature is requested independently.
  ServerContext(compaction: Bool, editing: Bool)
}

/// A prior response that the harness has reauthorized for the input.
/// Rebuild from permitted sources when provenance or permission changes.
pub type ProviderState {
  /// Scope the provider handle to its origin and authorized context.
  ProviderState(
    provider: String,
    cache_key: String,
    response_id: String,
    sources: List(String),
  )
}

/// One authorized request. The caller supplies all generation choices.
pub type ModelRequest {
  /// The reference correlates a send with its result independently of the provider message ID.
  ModelRequest(
    reference: String,
    model: Model,
    instructions: List(InstructionBlock),
    tools: List(ToolDefinition),
    messages: List(Message),
    output: Option(Json),
    effort: Effort,
    max_output_tokens: Int,
    cache: CachePolicy,
    context: ServerContext,
    state: Option(ProviderState),
    cache_key: String,
  )
}

/// A provider response can contain only assistant parts.
pub type ModelResponse {
  /// Record the provider's usage and observations with its actual stop reason.
  ModelResponse(
    message_id: String,
    parts: List(AssistantPart),
    stop: StopReason,
    usage: Usage,
    state: Option(ProviderState),
    rate_observation: Option(RateObservation),
  )
}

/// Correlate a successful response without retaining the request body or settings.
pub type ModelReceipt {
  /// The request reference comes from the harness and the message ID comes from the provider.
  ModelReceipt(
    reference: String,
    provider: String,
    model_id: String,
    response: ModelResponse,
  )
}

/// What the provider reported about a particular allowance. A snapshot
/// provides evidence and cannot reserve capacity for another caller.
pub type RateObservation {
  /// Use a non-secret quota scope identifier. Different counters can reset separately.
  RateObservation(
    scope: String,
    observed_at: Timestamp,
    counters: List(RateCounter),
  )
}

/// Evidence for one provider-defined unit.
pub type RateCounter {
  /// Missing evidence stays absent. Zero remaining is a distinct observation.
  RateCounter(unit: String, remaining: Option(Int), reset_at: Option(Timestamp))
}

/// Why the provider ended this response.
pub type StopReason {
  /// The assistant finished its turn.
  EndOfTurn
  /// The assistant requested tools.
  ToolUseRequested
  /// Generation stopped at the requested output boundary.
  OutputTokensReached
  /// The model refused the request.
  ModelRefused
  /// The available context was exhausted.
  ContextFull
  /// The provider paused work.
  PausedByProvider
}

/// Private events for an authorized adapter consumer. Keep these out of public feeds.
pub type ModelEvent {
  /// Unchecked text.
  TextDelta(text: String)
  /// Private reasoning content.
  ReasoningDelta(text: String)
  /// Unchecked arguments correlated to a provider call.
  ToolInputDelta(call_id: String, json_fragment: String)
}

/// Explicit support reported by an adapter for one model.
pub type Capabilities {
  /// Each feature is independent. Context size is a provider observation.
  Capabilities(
    context_tokens: Int,
    forced_tool_use: Bool,
    structured_output: Bool,
    automatic_cache: Bool,
    server_compaction: Bool,
    holds_state: Bool,
  )
}

/// Bind the adapter to its own settings and model description function.
///
/// ### Describe an independent adapter <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/adapter.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure, CredentialsRejected}
/// import dream_agent/provider.{
///   type Capabilities, type ModelEvent, type ModelRequest, type ModelResponse,
///   type Provider, type ProviderSettings, Capabilities, create_settings,
///   get_capabilities, provider,
/// }
/// import gleam/erlang/process.{type Subject}
///
/// pub fn adapter() -> Provider {
///   provider(
///     name: "example",
///     settings: create_settings(),
///     send: send_request,
///     describe: features,
///   )
/// }
///
/// pub fn capabilities() -> Capabilities {
///   get_capabilities(adapter(), "example-model")
/// }
///
/// fn features(_model_id: String) -> Capabilities {
///   Capabilities(
///     context_tokens: 8192,
///     forced_tool_use: False,
///     structured_output: True,
///     automatic_cache: False,
///     server_compaction: False,
///     holds_state: False,
///   )
/// }
///
/// fn send_request(
///   _settings: ProviderSettings,
///   _request: ModelRequest,
///   _events: Subject(ModelEvent),
/// ) -> Result(ModelResponse, ProviderFailure) {
///   Error(CredentialsRejected)
/// }
/// ```
pub fn provider(
  name name: String,
  settings settings: ProviderSettings,
  send send: fn(ProviderSettings, ModelRequest, Subject(ModelEvent)) ->
    Result(ModelResponse, ProviderFailure),
  describe describe: fn(String) -> Capabilities,
) -> Provider {
  Provider(name, settings, send, describe)
}

/// Return the adapter name used for registry lookup without exposing credentials.
///
/// ### Resolve an adapter for a selected model <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered_provider.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{type Registry, find_provider}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/provider.{type Model, get_name}
/// import dream_errors.{type Error}
/// import gleam/result.{map}
///
/// pub fn registered_provider(
///   model: Model,
///   registry: Registry(services),
/// ) -> Result(String, Error(AgentError)) {
///   find_provider(model, registry) |> map(get_name)
/// }
/// ```
pub fn get_name(provider: Provider) -> String {
  provider.name
}

/// Begin with no URL override and no credential headers.
///
/// ### Read an explicit endpoint <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/settings.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/provider.{create_settings, get_base_url, set_base_url}
/// import gleam/option.{type Option}
///
/// pub fn settings() -> Option(String) {
///   create_settings() |> set_base_url("https://example.invalid") |> get_base_url
/// }
/// ```
pub fn create_settings() -> ProviderSettings {
  ProviderSettings(None, [])
}

/// Supply the base URL to the adapter.
///
/// ### Read an explicit endpoint <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/settings.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/provider.{create_settings, get_base_url, set_base_url}
/// import gleam/option.{type Option}
///
/// pub fn settings() -> Option(String) {
///   create_settings() |> set_base_url("https://example.invalid") |> get_base_url
/// }
/// ```
pub fn set_base_url(
  settings: ProviderSettings,
  url: String,
) -> ProviderSettings {
  ProviderSettings(..settings, base_url: Some(url))
}

/// Read the explicitly supplied URL override.
///
/// ### Read an explicit endpoint <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/settings.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/provider.{create_settings, get_base_url, set_base_url}
/// import gleam/option.{type Option}
///
/// pub fn settings() -> Option(String) {
///   create_settings() |> set_base_url("https://example.invalid") |> get_base_url
/// }
/// ```
pub fn get_base_url(settings: ProviderSettings) -> Option(String) {
  settings.base_url
}

/// Pass a confidential header separately from the model request.
///
/// ### Pass credentials to the adapter <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/headers.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/provider.{
///   add_secret_header, create_settings, get_secret_headers,
/// }
///
/// pub fn headers(token: String) -> List(#(String, String)) {
///   create_settings()
///   |> add_secret_header("authorization", token)
///   |> get_secret_headers
/// }
/// ```
pub fn add_secret_header(
  settings: ProviderSettings,
  name: String,
  value: String,
) -> ProviderSettings {
  ProviderSettings(..settings, secret_headers: [
    #(name, value),
    ..settings.secret_headers
  ])
}

/// Read private settings in adapter code, in registration order.
///
/// ### Pass credentials to the adapter <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/headers.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/provider.{
///   add_secret_header, create_settings, get_secret_headers,
/// }
///
/// pub fn headers(token: String) -> List(#(String, String)) {
///   create_settings()
///   |> add_secret_header("authorization", token)
///   |> get_secret_headers
/// }
/// ```
pub fn get_secret_headers(
  settings: ProviderSettings,
) -> List(#(String, String)) {
  reverse(settings.secret_headers)
}

/// Read the model features reported by the selected integration.
///
/// ### Describe an independent adapter <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/adapter.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure, CredentialsRejected}
/// import dream_agent/provider.{
///   type Capabilities, type ModelEvent, type ModelRequest, type ModelResponse,
///   type Provider, type ProviderSettings, Capabilities, create_settings,
///   get_capabilities, provider,
/// }
/// import gleam/erlang/process.{type Subject}
///
/// pub fn adapter() -> Provider {
///   provider(
///     name: "example",
///     settings: create_settings(),
///     send: send_request,
///     describe: features,
///   )
/// }
///
/// pub fn capabilities() -> Capabilities {
///   get_capabilities(adapter(), "example-model")
/// }
///
/// fn features(_model_id: String) -> Capabilities {
///   Capabilities(
///     context_tokens: 8192,
///     forced_tool_use: False,
///     structured_output: True,
///     automatic_cache: False,
///     server_compaction: False,
///     holds_state: False,
///   )
/// }
///
/// fn send_request(
///   _settings: ProviderSettings,
///   _request: ModelRequest,
///   _events: Subject(ModelEvent),
/// ) -> Result(ModelResponse, ProviderFailure) {
///   Error(CredentialsRejected)
/// }
/// ```
pub fn get_capabilities(provider: Provider, model_id: String) -> Capabilities {
  provider.describe(model_id)
}

/// Invoke the selected adapter for this request. Pass a dedicated subject
/// for this request's private events. The caller rechecks source permissions.
///
/// ### Correlate an adapter response <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/dispatch.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/provider.{
///   type ModelEvent, type ModelReceipt, type ModelRequest, type Provider,
///   run_request,
/// }
/// import dream_errors.{type Error}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn dispatch(
///   request: ModelRequest,
///   adapter: Provider,
///   events: Subject(ModelEvent),
/// ) -> Result(ModelReceipt, Error(AgentError)) {
///   run_request(request, adapter, events: events)
/// }
/// ```
pub fn run_request(
  request: ModelRequest,
  provider: Provider,
  events events: Subject(ModelEvent),
) -> Result(ModelReceipt, Error(AgentError)) {
  case request.model.provider == provider.name {
    False -> Error(create_failure(request, ProviderMismatch))
    True -> run_scoped_request(request, provider, events)
  }
}

fn run_scoped_request(
  request: ModelRequest,
  provider: Provider,
  events: Subject(ModelEvent),
) -> Result(ModelReceipt, Error(AgentError)) {
  case match_state(request.state, request) {
    False -> Error(create_failure(request, StateMismatch))
    True ->
      apply_adapter(provider.send(provider.settings, request, events), request)
  }
}

fn match_state(state: Option(ProviderState), request: ModelRequest) -> Bool {
  case state {
    None -> True
    Some(previous) -> match_origin(previous, request)
  }
}

fn match_origin(previous: ProviderState, request: ModelRequest) -> Bool {
  previous.provider == request.model.provider
  && previous.cache_key == request.cache_key
}

fn apply_adapter(
  result: Result(ModelResponse, ProviderFailure),
  request: ModelRequest,
) -> Result(ModelReceipt, Error(AgentError)) {
  case result {
    Error(failure) -> Error(create_failure(request, failure))
    Ok(response) -> create_receipt(response, request)
  }
}

fn create_receipt(
  response: ModelResponse,
  request: ModelRequest,
) -> Result(ModelReceipt, Error(AgentError)) {
  case match_state(response.state, request) {
    False -> Error(create_failure(request, StateMismatch))
    True ->
      Ok(ModelReceipt(
        request.reference,
        request.model.provider,
        request.model.id,
        response,
      ))
  }
}

fn create_failure(
  request: ModelRequest,
  failure: ProviderFailure,
) -> Error(AgentError) {
  AgentError(None, None, ProviderFailed(request.reference, failure))
  |> agent_error_to_dream_error
}
