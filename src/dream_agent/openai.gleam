//// Encode authorized OpenAI Responses inputs and read private streamed replies.
//// This module makes no network calls and holds no credentials.

import dream_agent/embedder.{
  type Embedder, Embedding, IndexedEmbedding, create_embedder,
}
import dream_agent/error.{type AgentError}
import dream_agent/failure.{type ProviderFailure, ResponseUnreadable}
import dream_agent/internal/openai/binding.{provider_name}
import dream_agent/internal/openai/request.{
  type Context, First, Follow, Private, get_sources, serialize_body,
}
import dream_agent/internal/openai/response.{
  type State, apply_event, create_bound_state, create_state,
}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/outcome.{ProviderFailed}
import dream_agent/provider.{
  type EventStream, type Model, type ModelEvent, type ModelRequest,
  type ModelResponse, Model, ModelOptions, apply_chunk, create_event_stream,
  get_stream_result,
}
import dream_agent/usage.{type Usage, Usage}
import dream_errors.{type Error}
import gleam/dynamic/decode.{dynamic, field, float, one_of, run, success}
import gleam/erlang/process.{type Subject}
import gleam/int.{to_float}
import gleam/json.{array, int, object, parse, string, to_string}
import gleam/list.{map}
import gleam/option.{type Option, None, Some}
import gleam/result.{map as map_result, map_error, try}

/// Expected vector width and whether the model accepts a width parameter.
pub type EmbeddingDimensions {
  /// Validate the model's native width without sending a dimensions field.
  NativeDimensions(expected: Int)
  /// Request this width and validate every returned vector.
  RequestDimensions(expected: Int)
}

/// The trusted harness admits and authenticates each POST and saves usage.
/// A successful send returns the private JSON body. Supply safe typed errors.
pub type EmbeddingService {
  /// The send callback receives the endpoint path and exact request body.
  EmbeddingService(
    send: fn(String, String) -> Result(String, ProviderFailure),
    save_usage: fn(String, Usage) -> Result(Nil, Error(AgentError)),
  )
}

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
  Request(
    input: ModelRequest,
    context: Context,
    detail: Option(String),
    prompt_cache_options: Bool,
  )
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
  Request(input, conversation_to_context(conversation), None, False)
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

/// Declare that the selected model supports prompt_cache_options.
/// Keep the requested cache policy and trusted organizational key.
///
/// ### Serialize supported prompt cache options <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/response_cache.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/openai.{
///   type Request, serialize_request, set_prompt_cache_options,
/// }
///
/// pub fn response_cache(request: Request) -> Result(String, ProviderFailure) {
///   request |> set_prompt_cache_options |> serialize_request
/// }
/// ```
pub fn set_prompt_cache_options(request: Request) -> Request {
  Request(..request, prompt_cache_options: True)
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
  serialize_body(
    request.input,
    request.context,
    request.detail,
    request.prompt_cache_options,
  )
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

/// Build a float-vector adapter for the OpenAI embeddings endpoint.
/// Save usage before checking vector completeness so a malformed batch
/// cannot hide reported spend. The harness owns admission and credentials.
///
/// ### Request an embedding width <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/openai_vectors.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/embedder.{type Embedder}
/// import dream_agent/openai.{
///   type EmbeddingService, RequestDimensions, create_openai_embedding,
/// }
/// import gleam/option.{type Option}
///
/// pub fn vectors(size: Int) -> Option(Embedder(EmbeddingService)) {
///   create_openai_embedding(
///     "text-embedding-3-small",
///     dimensions: RequestDimensions(size),
///   )
/// }
/// ```
pub fn create_openai_embedding(
  model: String,
  dimensions dimensions: EmbeddingDimensions,
) -> Option(Embedder(EmbeddingService)) {
  create_embedder(
    fn(service, documents) {
      run_embeddings(service, documents, model, dimensions)
    },
    dimensions: dimensions.expected,
  )
}

fn run_embeddings(service: EmbeddingService, documents, model, dimensions) {
  let body = serialize_embeddings(documents, model, dimensions)
  use raw <- try(
    service.send("/v1/embeddings", body) |> map_error(embedding_error),
  )
  use data <- try(parse(raw, dynamic) |> map_error(invalid_embeddings))
  use usage <- try(
    run(data, embedding_usage()) |> map_error(invalid_embeddings),
  )
  use Nil <- try(record_usage(service, model, usage))
  run(data, embedding_data()) |> map_error(invalid_embeddings)
}

fn serialize_embeddings(documents, model, dimensions) {
  let fields = [
    #("model", string(model)),
    #("input", array(documents, string)),
    #("encoding_format", string("float")),
  ]
  case dimensions {
    NativeDimensions(_) -> object(fields)
    RequestDimensions(width) -> object([#("dimensions", int(width)), ..fields])
  }
  |> to_string
}

fn embedding_usage() {
  use counts <- field("usage", token_counts())
  success(counts)
}

fn token_counts() {
  use prompt <- field("prompt_tokens", decode.int)
  use total <- field("total_tokens", decode.int)
  success(#(prompt, total))
}

fn record_usage(service: EmbeddingService, model, usage) {
  let #(prompt, total) = usage
  case valid_usage(prompt, total) {
    True -> service.save_usage(model, Usage(prompt, 0, 0, 0, 1, 0))
    False -> Error(invalid_embeddings(Nil))
  }
}

fn valid_usage(prompt, total) {
  prompt >= 0 && prompt == total
}

fn embedding_data() {
  use rows <- field("data", decode.list(embedding_row()))
  success(rows)
}

fn embedding_row() {
  let coordinate = one_of(float, or: [decode.map(decode.int, to_float)])
  use index <- field("index", decode.int)
  use values <- field("embedding", decode.list(coordinate))
  success(IndexedEmbedding(index, Embedding(values)))
}

fn invalid_embeddings(_reason) {
  embedding_error(ResponseUnreadable("Invalid OpenAI embedding response"))
}

fn embedding_error(failure) {
  create_error(ProviderFailed(provider_name, failure))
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
