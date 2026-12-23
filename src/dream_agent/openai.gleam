//// Encode authorized OpenAI Responses inputs and read private streamed replies.
//// This module makes no network calls and holds no credentials.

import dream_agent/failure.{type ProviderFailure}
import dream_agent/internal/openai/binding.{provider_name}
import dream_agent/internal/openai/request.{
  type Context, First, Follow, Private, get_sources, serialize_body,
}
import dream_agent/internal/openai/response.{
  type State, apply_event, create_bound_state, create_state,
}
import dream_agent/provider.{
  type EventStream, type Model, type ModelEvent, type ModelRequest,
  type ModelResponse, Model, ModelOptions, apply_chunk, create_event_stream,
  get_stream_result,
}
import gleam/erlang/process.{type Subject}
import gleam/list.{map}
import gleam/option.{type Option, None, Some}
import gleam/result.{map as map_result, try}

/// Incremental reader for a single private Responses stream.
pub opaque type ResponseStream {
  /// Preserve the transport framing and the provider's item correlations.
  ResponseStream(stream: EventStream(State, ModelResponse))
}

/// The harness decides whether this request uses provider-held history.
pub type Conversation {
  /// Rebuild from permitted journal items and disable storage.
  Stateless
  /// Explicitly opt in to storage for the first response.
  StartConversation
  /// Supply the original source sequence after fresh authorization and the
  /// unfulfilled calls from that exact response. Send just the new input.
  ContinueConversation(
    authorized_sources: List(String),
    pending: List(PendingCall),
  )
}

/// A previous provider call awaiting an observation.
pub type PendingCall {
  /// Use the provider's call ID and function name, never a business key.
  PendingCall(call_id: String, name: String)
}

/// Required by the provider for an image. Support depends on the model.
pub type ImageDetail {
  /// Delegate image fidelity to the selected model.
  Automatic
  /// Ask for low detail.
  LowDetail
  /// Ask for high detail.
  HighDetail
  /// Request the original image detail.
  OriginalDetail
}

/// An input paired with a deliberate storage choice.
pub opaque type Request {
  /// The internal settings never appear as free-form model arguments.
  Request(input: ModelRequest, context: Context, detail: Option(String))
}

/// Identify the Responses adapter and the caller's model.
///
/// ### Build a self-contained Responses request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/responses_body.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/message.{UserMessage, UserText}
/// import dream_agent/openai.{
///   Stateless, create_openai_model, create_request, serialize_request,
/// }
/// import dream_agent/provider.{
///   type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
/// }
/// import gleam/option.{None}
///
/// pub fn responses_body(
///   model_id: String,
///   effort: Effort,
///   tokens: Int,
/// ) -> Result(String, ProviderFailure) {
///   ModelRequest(
///     reference: "translate",
///     model: create_openai_model(model_id),
///     instructions: [StableInstructions("Translate into Italian.")],
///     tools: [],
///     messages: [UserMessage([UserText("Good morning")])],
///     output: None,
///     effort:,
///     max_output_tokens: tokens,
///     cache: NoCache,
///     context: ServerContext(False, False),
///     state: None,
///     cache_key: "example",
///   )
///   |> create_request(Stateless)
///   |> serialize_request
/// }
/// ```
pub fn create_openai_model(id: String) -> Model {
  Model(provider_name, id, ModelOptions([]))
}

/// Prepare a previously authorized input for encoding.
///
/// ### Build a self-contained Responses request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/responses_body.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/message.{UserMessage, UserText}
/// import dream_agent/openai.{
///   Stateless, create_openai_model, create_request, serialize_request,
/// }
/// import dream_agent/provider.{
///   type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
/// }
/// import gleam/option.{None}
///
/// pub fn responses_body(
///   model_id: String,
///   effort: Effort,
///   tokens: Int,
/// ) -> Result(String, ProviderFailure) {
///   ModelRequest(
///     reference: "translate",
///     model: create_openai_model(model_id),
///     instructions: [StableInstructions("Translate into Italian.")],
///     tools: [],
///     messages: [UserMessage([UserText("Good morning")])],
///     output: None,
///     effort:,
///     max_output_tokens: tokens,
///     cache: NoCache,
///     context: ServerContext(False, False),
///     state: None,
///     cache_key: "example",
///   )
///   |> create_request(Stateless)
///   |> serialize_request
/// }
/// ```
pub fn create_request(
  input: ModelRequest,
  conversation: Conversation,
) -> Request {
  Request(input, conversation_to_context(conversation), None)
}

/// Select the required detail for user images and tool result images.
///
/// ### Select image fidelity explicitly <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/responses_image.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/openai.{
///   type ImageDetail, Stateless, create_request, serialize_request,
///   set_image_detail,
/// }
/// import dream_agent/provider.{type ModelRequest}
///
/// pub fn responses_image(
///   input: ModelRequest,
///   detail: ImageDetail,
/// ) -> Result(String, ProviderFailure) {
///   input
///   |> create_request(Stateless)
///   |> set_image_detail(detail)
///   |> serialize_request
/// }
/// ```
pub fn set_image_detail(request: Request, detail: ImageDetail) -> Request {
  Request(..request, detail: Some(detail_to_string(detail)))
}

/// Check references and emit the streamed Responses JSON body.
///
/// ### Build a self-contained Responses request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/responses_body.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/message.{UserMessage, UserText}
/// import dream_agent/openai.{
///   Stateless, create_openai_model, create_request, serialize_request,
/// }
/// import dream_agent/provider.{
///   type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
/// }
/// import gleam/option.{None}
///
/// pub fn responses_body(
///   model_id: String,
///   effort: Effort,
///   tokens: Int,
/// ) -> Result(String, ProviderFailure) {
///   ModelRequest(
///     reference: "translate",
///     model: create_openai_model(model_id),
///     instructions: [StableInstructions("Translate into Italian.")],
///     tools: [],
///     messages: [UserMessage([UserText("Good morning")])],
///     output: None,
///     effort:,
///     max_output_tokens: tokens,
///     cache: NoCache,
///     context: ServerContext(False, False),
///     state: None,
///     cache_key: "example",
///   )
///   |> create_request(Stateless)
///   |> serialize_request
/// }
/// ```
pub fn serialize_request(request: Request) -> Result(String, ProviderFailure) {
  serialize_body(request.input, request.context, request.detail)
}

/// Start a reader. Send unchecked deltas only to trusted consumers.
///
/// ### Read a streamed Responses reply <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/streamed_response.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/openai.{
///   apply_response_chunk, create_response_stream, get_response,
/// }
/// import dream_agent/provider.{type ModelEvent, type ModelResponse}
/// import gleam/erlang/process.{type Subject}
/// import gleam/list.{try_fold}
/// import gleam/result.{try}
///
/// pub fn streamed_response(
///   chunks: List(BitArray),
///   events: Subject(ModelEvent),
/// ) -> Result(ModelResponse, ProviderFailure) {
///   let initial = create_response_stream(events:)
///   use final <- try(try_fold(chunks, initial, apply_response_chunk))
///   get_response(final)
/// }
/// ```
pub fn create_response_stream(
  events events: Subject(ModelEvent),
) -> ResponseStream {
  ResponseStream(create_event_stream(create_state(events), handle: apply_event))
}

/// Accept bytes that may cross a UTF-8 or SSE boundary.
///
/// ### Read a streamed Responses reply <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/streamed_response.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/openai.{
///   apply_response_chunk, create_response_stream, get_response,
/// }
/// import dream_agent/provider.{type ModelEvent, type ModelResponse}
/// import gleam/erlang/process.{type Subject}
/// import gleam/list.{try_fold}
/// import gleam/result.{try}
///
/// pub fn streamed_response(
///   chunks: List(BitArray),
///   events: Subject(ModelEvent),
/// ) -> Result(ModelResponse, ProviderFailure) {
///   let initial = create_response_stream(events:)
///   use final <- try(try_fold(chunks, initial, apply_response_chunk))
///   get_response(final)
/// }
/// ```
pub fn apply_response_chunk(
  stream: ResponseStream,
  bytes: BitArray,
) -> Result(ResponseStream, ProviderFailure) {
  map_result(apply_chunk(stream.stream, bytes), ResponseStream)
}

/// Read a fully checked terminal reply. Incomplete output cannot request tools.
///
/// ### Read a streamed Responses reply <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/streamed_response.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/openai.{
///   apply_response_chunk, create_response_stream, get_response,
/// }
/// import dream_agent/provider.{type ModelEvent, type ModelResponse}
/// import gleam/erlang/process.{type Subject}
/// import gleam/list.{try_fold}
/// import gleam/result.{try}
///
/// pub fn streamed_response(
///   chunks: List(BitArray),
///   events: Subject(ModelEvent),
/// ) -> Result(ModelResponse, ProviderFailure) {
///   let initial = create_response_stream(events:)
///   use final <- try(try_fold(chunks, initial, apply_response_chunk))
///   get_response(final)
/// }
/// ```
pub fn get_response(
  stream: ResponseStream,
) -> Result(ModelResponse, ProviderFailure) {
  get_stream_result(stream.stream)
}

/// Bind a private reader to a stored request. Supply the newly authorized
/// source identities. The checked prior sequence is preserved on continuation.
///
/// ### Read a reply with authorized sources <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/held_response.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/openai.{
///   type Request, apply_response_chunk, create_held_stream, get_response,
/// }
/// import dream_agent/provider.{type ModelEvent, type ModelResponse}
/// import gleam/erlang/process.{type Subject}
/// import gleam/list.{try_fold}
/// import gleam/result.{try}
///
/// pub fn held_response(
///   request: Request,
///   sources: List(String),
///   chunks: List(BitArray),
///   events: Subject(ModelEvent),
/// ) -> Result(ModelResponse, ProviderFailure) {
///   use initial <- try(create_held_stream(request, sources:, events:))
///   use final <- try(try_fold(chunks, initial, apply_response_chunk))
///   get_response(final)
/// }
/// ```
pub fn create_held_stream(
  request: Request,
  sources added: List(String),
  events events: Subject(ModelEvent),
) -> Result(ResponseStream, ProviderFailure) {
  use sources <- try(get_sources(request.input, request.context, added))
  let state = create_bound_state(events, request.input.cache_key, sources)
  Ok(ResponseStream(create_event_stream(state, handle: apply_event)))
}

fn conversation_to_context(conversation: Conversation) -> Context {
  case conversation {
    Stateless -> Private
    StartConversation -> First
    ContinueConversation(sources, calls) ->
      Follow(sources, map(calls, call_to_pair))
  }
}

fn call_to_pair(call: PendingCall) -> #(String, String) {
  #(call.call_id, call.name)
}

fn detail_to_string(detail: ImageDetail) -> String {
  case detail {
    Automatic -> "auto"
    LowDetail -> "low"
    HighDetail -> "high"
    OriginalDetail -> "original"
  }
}
