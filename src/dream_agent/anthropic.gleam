//// Prepare private requests and read streamed Messages responses. This module
//// performs no network operation and grants no authority to invoke a tool.

import dream_agent/failure.{type ProviderFailure}
import dream_agent/internal/anthropic/binding.{Direct, get_provider_name}
import dream_agent/internal/anthropic/request.{serialize_body}
import dream_agent/internal/anthropic/response.{
  type State, apply_event, create_state,
}
import dream_agent/provider.{
  type EventStream, type Model, type ModelEvent, type ModelRequest,
  type ModelResponse, Model, ModelOptions, apply_chunk, create_event_stream,
  get_stream_result,
}
import gleam/erlang/process.{type Subject}
import gleam/result.{map}

/// A private streamed response bound to one request and its diagnostic subject.
pub opaque type ResponseStream {
  /// Retain both the framing state and the Messages decoder.
  ResponseStream(stream: EventStream(State, ModelResponse))
}

/// Select a Messages model by its provider ID. Choose a model that supports
/// the requested effort and input types.
///
/// ### Encode a private Messages request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/anthropic_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{create_anthropic_model, serialize_request}
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/message.{UserMessage, UserText}
/// import dream_agent/provider.{
///   type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
/// }
/// import gleam/option.{None}
///
/// pub fn anthropic_request(
///   model_id: String,
///   effort: Effort,
///   tokens: Int,
/// ) -> Result(String, ProviderFailure) {
///   ModelRequest(
///     reference: "first",
///     model: create_anthropic_model(model_id),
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
///   |> serialize_request
/// }
/// ```
pub fn create_anthropic_model(id: String) -> Model {
  Model(get_provider_name(Direct), id, ModelOptions([]))
}

/// Encode the streaming request body using the supplied output budget.
/// Pass only authorized history. This body contains private content.
/// Unsupported options and mismatched tool results fail locally.
///
/// ### Encode a private Messages request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/anthropic_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{create_anthropic_model, serialize_request}
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/message.{UserMessage, UserText}
/// import dream_agent/provider.{
///   type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
/// }
/// import gleam/option.{None}
///
/// pub fn anthropic_request(
///   model_id: String,
///   effort: Effort,
///   tokens: Int,
/// ) -> Result(String, ProviderFailure) {
///   ModelRequest(
///     reference: "first",
///     model: create_anthropic_model(model_id),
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
///   |> serialize_request
/// }
/// ```
pub fn serialize_request(
  request: ModelRequest,
) -> Result(String, ProviderFailure) {
  serialize_body(request, Direct)
}

/// Begin a response. Only trusted code should receive the unchecked deltas.
///
/// ### Read one streamed Messages response <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/streamed_message.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{
///   apply_response_chunk, create_response_stream, get_response,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/provider.{type ModelEvent, type ModelResponse}
/// import gleam/erlang/process.{type Subject}
/// import gleam/list.{try_fold}
/// import gleam/result.{try}
///
/// pub fn streamed_message(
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
  ResponseStream(create_event_stream(
    create_state(events, Direct),
    handle: apply_event,
  ))
}

/// Supply one transport fragment. Events may cross any byte boundary.
///
/// ### Read one streamed Messages response <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/streamed_message.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{
///   apply_response_chunk, create_response_stream, get_response,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/provider.{type ModelEvent, type ModelResponse}
/// import gleam/erlang/process.{type Subject}
/// import gleam/list.{try_fold}
/// import gleam/result.{try}
///
/// pub fn streamed_message(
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
  map(apply_chunk(stream.stream, bytes), ResponseStream)
}

/// Read the final response after a clean transport close. A provider stop
/// can preserve usable text even when no tool proposal is safe to invoke.
///
/// ### Read one streamed Messages response <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/streamed_message.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{
///   apply_response_chunk, create_response_stream, get_response,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/provider.{type ModelEvent, type ModelResponse}
/// import gleam/erlang/process.{type Subject}
/// import gleam/list.{try_fold}
/// import gleam/result.{try}
///
/// pub fn streamed_message(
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
