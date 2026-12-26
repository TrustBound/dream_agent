//// The adapter boundary. Keep settings and raw model events private. Supply
//// an authorized context, an explicit request identity and the provider's
//// own capabilities. This module schedules no work and makes no policy choices.

import dream_agent/action.{type AttemptId}
import dream_agent/error.{type AgentError}
import dream_agent/failure.{
  type ProviderFailure, ConnectionFailed, CredentialsRejected, InvalidRequest,
  Overloaded, ProviderMismatch, RateLimited, RequestRejected, ResponseFailed,
  ResponseUnreadable, SpendCapReached, StateMismatch, StreamBroken,
  StreamRejected,
}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/internal/provider/sse.{
  type Frame, type Reader, create_reader, parse_chunk, validate_end,
}
import dream_agent/limit.{type SpendMode}
import dream_agent/message.{type AssistantPart, type Message}
import dream_agent/outcome.{type Reason, ProviderFailed, RealModelCallRefused}
import dream_agent/protection.{type Secrets, add_text}
import dream_agent/usage.{type Usage}
import dream_errors.{type Error, get_cause}
import gleam/erlang/process.{type Subject, send}
import gleam/json.{type Json}
import gleam/list.{fold, reverse, try_fold}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}
import gleam/string.{lowercase, split_once, trim}
import gleam/time/timestamp.{type Timestamp}

/// One proposed billable invocation. Allocate a fresh ID for another
/// attempt, including a retry of the same logical request.
pub type ModelAttempt {
  /// The request contains no API credentials.
  ModelAttempt(id: AttemptId, request: ModelRequest)
}

/// Evidence returned by the caller's atomic budget admission.
pub type BudgetEntry(budget) {
  /// The budget supplies its own identity and spending mode.
  BudgetEntry(budget: budget, mode: SpendMode)
}

/// Integrate the provider gate and the application's accounting store.
pub type Admission(turn, budget) {
  /// Acquire the provider turn first. Admit all applicable budgets in a
  /// single durable operation before dispatch. Finish every acquired turn
  /// even if the budget refused it. A failure to finish needs reconciliation.
  Admission(
    enter: fn(ModelAttempt) -> Result(turn, Error(AgentError)),
    admit: fn(ModelAttempt, turn) ->
      Result(List(BudgetEntry(budget)), Error(AgentError)),
    finish: fn(ModelAttempt, turn, AttemptOutcome(budget)) ->
      Result(Nil, Error(AgentError)),
  )
}

/// Where to direct a provider failure. No case schedules another call.
pub type FailureGuidance {
  /// Route the original rate evidence to the shared provider gate once.
  ConsultGate
  /// Ask the existing policy whether to back off. Reconcile exposure first.
  ConsultBackoff
  /// The provider refused the operation permanently for this request.
  Terminal
  /// No retry guidance was supplied for this cause.
  NoGuidance
}

/// Evidence passed to the owner of the acquired turn.
pub type AttemptOutcome(budget) {
  /// Nothing reached the provider. Return the unused turn.
  BudgetRefused(error: Error(AgentError))
  /// Use the receipt for settlement and rate observations.
  ModelReceived(budgets: List(BudgetEntry(budget)), receipt: ModelReceipt)
  /// Preserve uncertain exposure. A transport failure does not prove no work.
  ModelFailed(
    budgets: List(BudgetEntry(budget)),
    error: Error(AgentError),
    guidance: FailureGuidance,
  )
}

/// Separate refusal before a turn from an attempt with a finalization step.
pub type AttemptResult(budget) {
  /// No turn was acquired and nothing was sent.
  NotAdmitted(error: Error(AgentError))
  /// The completion callback recorded this outcome, including any refusal.
  Recorded(outcome: AttemptOutcome(budget))
  /// Recover by attempt ID. Do not dispatch again to repair a lost write.
  Unreconciled(outcome: AttemptOutcome(budget), error: Error(AgentError))
}

type Route {
  Route(destination: Destination, settings: ProviderSettings)
}

type Destination {
  Live(
    fn(ProviderSettings, ModelRequest, Subject(ModelEvent)) ->
      Result(ModelResponse, ProviderFailure),
  )
  Fixture(
    fn(ModelRequest) -> Result(Result(ModelResponse, ProviderFailure), Reason),
  )
}

/// A named integration with separate configuration and adapter callbacks.
pub opaque type Provider {
  /// Use named functions and pass secrets only in the settings.
  Provider(
    name: String,
    settings: ProviderSettings,
    destination: Option(Destination),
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
  /// Ask the provider to enforce this schema as well as the local reader.
  StrictToolDefinition(name: String, description: String, input: Json)
  /// An explicit file memory binding. Claude uses its native descriptor.
  /// Keep the ordinary schema for providers that use function tools.
  MemoryToolDefinition(name: String, description: String, input: Json)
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

/// How the adapter reports remaining capacity.
pub type RateSource {
  /// Anthropic Messages with absolute reset timestamps.
  AnthropicRates
  /// OpenAI Responses with reset durations.
  OpenAIRates
  /// Use application settings for a provider without rate counters.
  StatedOnly
}

/// Application settings, independent of any observed provider counters.
pub type StatedRates {
  /// An absent setting supplies no ceiling. Zero is an explicit value.
  StatedRates(requests_per_minute: Option(Int), tokens_per_minute: Option(Int))
}

/// Provider advice for the owner of this key's allowance.
pub type RateReport {
  /// Reported ceilings use provider periods and do not replace stated settings.
  RateReport(
    source: RateSource,
    stated: StatedRates,
    reported_limits: List(#(String, Int)),
    observation: Option(RateObservation),
    retry_after_milliseconds: Option(Int),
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
  /// The provider matched a stop sequence.
  StopSequenceReached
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
  /// The provider could not enforce the requested schema. Keep the usage.
  SchemaEnforcementFailed
  /// The provider supplied an incomplete outcome with no more specific mapping.
  ResponseIncomplete(reason: Option(String))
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

/// One private server-sent event. Never forward raw event data to a user feed.
pub type ServerEvent {
  /// The event name, last event ID and data joined with line feeds.
  ServerEvent(name: String, id: String, data: String)
}

/// The adapter identifies its own terminal event.
pub type StreamStep(state, output) {
  /// More complete events are needed to produce a response.
  Reading(state)
  /// No further data events should follow this provider result.
  ResponseReady(output)
}

/// Incremental state owned by one request. Never reuse it across responses.
pub opaque type EventStream(state, output) {
  /// Keep the private adapter state separate from transport framing.
  EventStream(
    reader: Reader,
    step: StreamStep(state, output),
    handle: fn(state, ServerEvent) ->
      Result(StreamStep(state, output), ProviderFailure),
  )
}

/// Begin reading bytes for one response. Supply the adapter's event decoder.
///
/// ### Decode private provider events incrementally <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/receive_events.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure, ResponseUnreadable}
/// import dream_agent/provider.{
///   type ServerEvent, type StreamStep, Reading, ResponseReady, apply_chunk,
///   create_event_stream, get_stream_result,
/// }
/// import gleam/list.{reverse, try_fold}
/// import gleam/result.{try}
///
/// pub fn receive_events(
///   chunks: List(BitArray),
/// ) -> Result(List(ServerEvent), ProviderFailure) {
///   let reader = create_event_stream([], handle: handle_event)
///   use final <- try(try_fold(chunks, reader, apply_chunk))
///   get_stream_result(final)
/// }
///
/// fn handle_event(
///   previous: List(ServerEvent),
///   event: ServerEvent,
/// ) -> Result(StreamStep(List(ServerEvent), List(ServerEvent)), ProviderFailure) {
///   case event.name, event.data {
///     "finish", "done" -> Ok(ResponseReady(reverse(previous)))
///     "fault", _ -> Error(ResponseUnreadable("Invalid example response"))
///     _, _ -> Ok(Reading([event, ..previous]))
///   }
/// }
/// ```
pub fn create_event_stream(
  initial: state,
  handle handle: fn(state, ServerEvent) ->
    Result(StreamStep(state, output), ProviderFailure),
) -> EventStream(state, output) {
  EventStream(create_reader(), Reading(initial), handle)
}

/// Supply the next bytes in transport order. A line or UTF-8 character may
/// span multiple chunks. Never retry an interrupted request here.
///
/// ### Decode private provider events incrementally <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/receive_events.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure, ResponseUnreadable}
/// import dream_agent/provider.{
///   type ServerEvent, type StreamStep, Reading, ResponseReady, apply_chunk,
///   create_event_stream, get_stream_result,
/// }
/// import gleam/list.{reverse, try_fold}
/// import gleam/result.{try}
///
/// pub fn receive_events(
///   chunks: List(BitArray),
/// ) -> Result(List(ServerEvent), ProviderFailure) {
///   let reader = create_event_stream([], handle: handle_event)
///   use final <- try(try_fold(chunks, reader, apply_chunk))
///   get_stream_result(final)
/// }
///
/// fn handle_event(
///   previous: List(ServerEvent),
///   event: ServerEvent,
/// ) -> Result(StreamStep(List(ServerEvent), List(ServerEvent)), ProviderFailure) {
///   case event.name, event.data {
///     "finish", "done" -> Ok(ResponseReady(reverse(previous)))
///     "fault", _ -> Error(ResponseUnreadable("Invalid example response"))
///     _, _ -> Ok(Reading([event, ..previous]))
///   }
/// }
/// ```
pub fn apply_chunk(
  stream: EventStream(state, output),
  bytes: BitArray,
) -> Result(EventStream(state, output), ProviderFailure) {
  use #(reader, events) <- try(parse_chunk(stream.reader, bytes))
  try_fold(events, EventStream(..stream, reader: reader), apply_frame)
}

/// Read the result only after the transport ends cleanly and the adapter
/// reports its terminal event. An unfinished event cannot complete a request.
///
/// ### Decode private provider events incrementally <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/receive_events.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure, ResponseUnreadable}
/// import dream_agent/provider.{
///   type ServerEvent, type StreamStep, Reading, ResponseReady, apply_chunk,
///   create_event_stream, get_stream_result,
/// }
/// import gleam/list.{reverse, try_fold}
/// import gleam/result.{try}
///
/// pub fn receive_events(
///   chunks: List(BitArray),
/// ) -> Result(List(ServerEvent), ProviderFailure) {
///   let reader = create_event_stream([], handle: handle_event)
///   use final <- try(try_fold(chunks, reader, apply_chunk))
///   get_stream_result(final)
/// }
///
/// fn handle_event(
///   previous: List(ServerEvent),
///   event: ServerEvent,
/// ) -> Result(StreamStep(List(ServerEvent), List(ServerEvent)), ProviderFailure) {
///   case event.name, event.data {
///     "finish", "done" -> Ok(ResponseReady(reverse(previous)))
///     "fault", _ -> Error(ResponseUnreadable("Invalid example response"))
///     _, _ -> Ok(Reading([event, ..previous]))
///   }
/// }
/// ```
pub fn get_stream_result(
  stream: EventStream(state, output),
) -> Result(output, ProviderFailure) {
  use Nil <- try(validate_end(stream.reader))
  case stream.step {
    Reading(_) -> Error(StreamBroken("Missing terminal event"))
    ResponseReady(output) -> Ok(output)
  }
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
  Provider(name, settings, Some(Live(send)), describe)
}

// Only this module can set the destination of the opaque provider. The
// built-in script and playback modules supply local responses.
@internal
pub fn create_fixture_provider(
  name name: String,
  answer answer: fn(ModelRequest) ->
    Result(Result(ModelResponse, ProviderFailure), Reason),
  describe describe: fn(String) -> Capabilities,
) -> Provider {
  Provider(name, create_settings(), Some(Fixture(answer)), describe)
}

// Only the opaque provider can discard a live sender during configuration.
@internal
pub fn set_offline(provider: Provider) -> Provider {
  case provider.destination {
    Some(Live(_)) -> Provider(..provider, destination: None)
    _ -> provider
  }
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

/// Invoke the adapter directly. Use run_attempt for coordinated execution.
/// This low-level operation does not acquire a turn or check a budget.
/// Pass a dedicated subject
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
  use route <- try(validate_route(request, provider))
  run_adapter(request, route, events)
}

/// Check the request reference, model identity and any held state before
/// reusing a receipt. The journal still owns the attempt association, access
/// checks and exact comparison with the original request.
///
/// ### Check a provider receipt <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/belongs_to_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/provider.{type ModelReceipt, type ModelRequest, match_receipt}
///
/// pub fn belongs_to_request(
///   request: ModelRequest,
///   receipt: ModelReceipt,
/// ) -> Bool {
///   match_receipt(request, receipt)
/// }
/// ```
pub fn match_receipt(request: ModelRequest, receipt: ModelReceipt) -> Bool {
  let expected = #(request.reference, request.model.provider, request.model.id)
  #(receipt.reference, receipt.provider, receipt.model_id) == expected
  && match_states(request, receipt.response)
}

/// Coordinate one attempt through a provider turn and budget admission.
/// Allocation, durable accounting and any retry decision belong to the driver.
/// Use a fresh attempt ID and go through admission again for each new call.
///
/// ### Dispatch through the provider gate and budget store <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/admitted_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/action.{type AttemptId}
/// import dream_agent/provider.{
///   type Admission, type AttemptResult, type ModelEvent, type ModelRequest,
///   type Provider, ModelAttempt, run_attempt,
/// }
/// import gleam/erlang/process.{type Subject}
///
/// pub fn admitted_request(
///   request: ModelRequest,
///   provider: Provider,
///   admission: Admission(turn, budget),
///   attempt: AttemptId,
///   events: Subject(ModelEvent),
/// ) -> AttemptResult(budget) {
///   run_attempt(ModelAttempt(attempt, request), provider, admission, events:)
/// }
/// ```
pub fn run_attempt(
  attempt: ModelAttempt,
  provider: Provider,
  admission: Admission(turn, budget),
  events events: Subject(ModelEvent),
) -> AttemptResult(budget) {
  run_observed_attempt(attempt, provider, admission, events, None)
}

/// Notify the private race before a successful reply can block on settlement.
@internal
pub fn run_observed_attempt(
  attempt: ModelAttempt,
  provider: Provider,
  admission: Admission(turn, budget),
  events: Subject(ModelEvent),
  observer: Option(Subject(Nil)),
) -> AttemptResult(budget) {
  case validate_route(attempt.request, provider) {
    Error(reason) -> NotAdmitted(reason)
    Ok(route) -> handle_turn(attempt, route, admission, events, observer)
  }
}

/// Register a provider's private header values without returning its settings.
/// Authorization bearer tokens are also protected on their own.
///
/// ### Protect an assembled field before JSON encoding <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/protected_field.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/protection.{add_text, create_secrets, remove_secrets}
/// import dream_agent/provider.{type Provider, add_header_secrets}
/// import gleam/json.{type Json, string}
/// import gleam/string.{concat}
///
/// pub fn protected_field(
///   chunks: List(String),
///   provider: Provider,
///   token token: String,
/// ) -> Json {
///   let secrets =
///     create_secrets() |> add_text(token) |> add_header_secrets(provider)
///   concat(chunks) |> remove_secrets(secrets) |> string
/// }
/// ```
pub fn add_header_secrets(secrets: Secrets, provider: Provider) -> Secrets {
  fold(provider.settings.secret_headers, secrets, add_header)
}

fn validate_route(
  request: ModelRequest,
  provider: Provider,
) -> Result(Route, Error(AgentError)) {
  case
    request.model.provider == provider.name,
    match_state(request.state, request)
  {
    False, _ -> Error(create_failure(request, ProviderMismatch))
    True, False -> Error(create_failure(request, StateMismatch))
    True, True -> validate_destination(provider)
  }
}

fn validate_destination(
  provider: Provider,
) -> Result(Route, Error(AgentError)) {
  case provider.destination {
    None -> Error(create_error(RealModelCallRefused))
    Some(destination) -> Ok(Route(destination, provider.settings))
  }
}

fn run_adapter(
  request: ModelRequest,
  route: Route,
  events: Subject(ModelEvent),
) -> Result(ModelReceipt, Error(AgentError)) {
  case route.destination {
    Live(send) -> apply_adapter(send(route.settings, request, events), request)
    Fixture(answer) -> apply_fixture(answer(request), request)
  }
}

fn apply_fixture(
  result: Result(Result(ModelResponse, ProviderFailure), Reason),
  request: ModelRequest,
) -> Result(ModelReceipt, Error(AgentError)) {
  case result {
    Error(reason) -> Error(create_error(reason))
    Ok(reply) -> apply_adapter(reply, request)
  }
}

fn handle_turn(
  attempt: ModelAttempt,
  route: Route,
  admission: Admission(turn, budget),
  events: Subject(ModelEvent),
  observer: Option(Subject(Nil)),
) -> AttemptResult(budget) {
  case admission.enter(attempt) {
    Error(reason) -> NotAdmitted(reason)
    Ok(turn) -> {
      let result =
        apply_admission(
          attempt.request,
          route,
          events,
          admission.admit(attempt, turn),
        )
      notify_response(observer, result)
      let recorded = admission.finish(attempt, turn, result)
      handle_completion(result, recorded)
    }
  }
}

fn notify_response(observer, result) {
  case observer, result {
    Some(target), ModelReceived(..) -> send(target, Nil)
    _, _ -> Nil
  }
}

fn apply_admission(
  request: ModelRequest,
  route: Route,
  events: Subject(ModelEvent),
  decision: Result(List(BudgetEntry(budget)), Error(AgentError)),
) -> AttemptOutcome(budget) {
  case decision {
    Error(reason) -> BudgetRefused(reason)
    Ok(entries) -> apply_result(run_adapter(request, route, events), entries)
  }
}

fn apply_result(
  result: Result(ModelReceipt, Error(AgentError)),
  entries: List(BudgetEntry(budget)),
) -> AttemptOutcome(budget) {
  case result {
    Ok(receipt) -> ModelReceived(entries, receipt)
    Error(reason) ->
      ModelFailed(entries, reason, get_guidance(get_cause(reason)))
  }
}

fn get_guidance(cause: AgentError) -> FailureGuidance {
  case cause.reason {
    ProviderFailed(_, RateLimited(_))
    | ProviderFailed(_, StreamRejected("throttlingException", _))
    | ProviderFailed(_, ResponseFailed(_, "rate_limit_exceeded", _)) ->
      ConsultGate
    ProviderFailed(_, Overloaded)
    | ProviderFailed(_, ConnectionFailed(_))
    | ProviderFailed(_, StreamBroken(_)) -> ConsultBackoff
    ProviderFailed(_, SpendCapReached)
    | ProviderFailed(_, CredentialsRejected)
    | ProviderFailed(_, RequestRejected(_, _, _))
    | ProviderFailed(_, InvalidRequest(_)) -> Terminal
    _ -> NoGuidance
  }
}

fn handle_completion(
  result: AttemptOutcome(budget),
  recorded: Result(Nil, Error(AgentError)),
) -> AttemptResult(budget) {
  case recorded {
    Ok(Nil) -> Recorded(result)
    Error(reason) -> Unreconciled(result, reason)
  }
}

fn match_states(request: ModelRequest, response: ModelResponse) -> Bool {
  match_state(request.state, request) && match_state(response.state, request)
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
  create_error(ProviderFailed(request.reference, failure))
}

fn apply_frame(
  stream: EventStream(state, output),
  frame: Frame,
) -> Result(EventStream(state, output), ProviderFailure) {
  case stream.step {
    Reading(state) ->
      apply_event(stream, state, ServerEvent(frame.name, frame.id, frame.data))
    ResponseReady(_) -> Error(ResponseUnreadable("Data after terminal event"))
  }
}

fn apply_event(
  stream: EventStream(state, output),
  state: state,
  event: ServerEvent,
) -> Result(EventStream(state, output), ProviderFailure) {
  use progress <- try(stream.handle(state, event))
  Ok(EventStream(..stream, step: progress))
}

fn add_header(secrets: Secrets, header: #(String, String)) -> Secrets {
  let #(name, value) = header
  let registered = add_text(secrets, value)
  case lowercase(name) {
    "authorization" | "proxy-authorization" ->
      add_authorization(registered, trim(value))
    _ -> registered
  }
}

fn add_authorization(secrets: Secrets, value: String) -> Secrets {
  case split_once(value, on: " ") {
    Ok(#(_scheme, token)) -> add_text(secrets, trim(token))
    Error(Nil) -> secrets
  }
}
