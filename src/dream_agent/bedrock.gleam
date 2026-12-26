//// Sign a Bedrock runtime POST for a trusted transport. A recording can
//// keep the request identity without including any authentication headers.

import dream_agent/bedrock_stream.{
  type Event, type Stream, apply_chunk, create_stream, get_stream_result,
  parse_model_chunk,
}
import dream_agent/embedder.{
  type Embedder, Embedding, IndexedEmbedding, create_embedder,
  set_document_requests,
}
import dream_agent/error.{type AgentError}
import dream_agent/failure.{
  type ProviderFailure, type RequestFault, CredentialsRejected, InvalidRequest,
  ResponseUnreadable,
}
import dream_agent/internal/anthropic/binding.{Bedrock, get_provider_name}
import dream_agent/internal/anthropic/events.{parse_message}
import dream_agent/internal/anthropic/request.{serialize_body}
import dream_agent/internal/anthropic/response.{
  type State, create_state, route_event,
}
import dream_agent/internal/bedrock/converse.{apply_event}
import dream_agent/internal/bedrock/request.{Support, validate_request} as converse_request
import dream_agent/internal/bedrock/signing.{
  type Target, build_headers, build_target,
}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/outcome.{ProviderFailed}
import dream_agent/provider.{
  type Capabilities, type Effort, type Model, type ModelEvent, type ModelRequest,
  type ModelResponse, type Provider, type StreamStep, Capabilities, Model,
  ModelOptions, create_settings, provider,
}
import dream_agent/usage.{type Usage, Usage}
import dream_errors.{type Error}
import gleam/bit_array.{from_string}
import gleam/dynamic/decode.{dynamic, field, float, one_of, run, success}
import gleam/erlang/process.{type Subject}
import gleam/int.{to_float}
import gleam/json.{type Json, bool, int, object, parse_bits, string, to_string}
import gleam/list.{index_map, try_map}
import gleam/option.{type Option, None, Some}
import gleam/result.{map, map_error, try}
import gleam/time/timestamp.{type Timestamp}

/// Supply a fresh admission for each Titan request, including repeated text.
/// Only the trusted transport receives the signed request. It returns private
/// response bytes or a safe provider failure without authentication details.
pub type EmbeddingService {
  /// The admission callback associates usage with this exact input position.
  EmbeddingService(
    host: String,
    region: String,
    at: fn() -> Timestamp,
    credentials: CredentialSource,
    admit: fn(String, Int) ->
      Result(fn(Usage) -> Result(Nil, Error(AgentError)), Error(AgentError)),
    send: Transport(BitArray),
  )
}

/// JSON operations on the runtime endpoint.
pub type Operation {
  /// Invoke a model with its own payload.
  InvokeModel
  /// Ask for the model's streaming response.
  InvokeModelStream
  /// Invoke the conversational interface.
  Converse
  /// Ask for a conversational response stream.
  ConverseStream
}

/// Body bytes must be exactly those sent on the wire.
pub type Request {
  /// Supply the trusted HTTPS endpoint authority without a scheme or path.
  /// Use a raw model ID or ARN. The signer encodes the path segment.
  Request(
    host: String,
    region: String,
    model_id: String,
    operation: Operation,
    body: BitArray,
  )
}

/// Private signing inputs supplied by the application. Never log this value.
pub opaque type Credentials {
  /// A session token accompanies temporary keys.
  Credentials(access: String, secret: String, token: Option(String))
}

/// A request identity without signed headers, credentials or a raw body.
pub type RequestRecord {
  /// Private metadata. Apply the audience policy before sharing.
  RequestRecord(
    method: String,
    host: String,
    path: String,
    region: String,
    body_sha256: String,
  )
}

/// Load a current credential snapshot for one send. None signals no identity.
pub type CredentialSource =
  fn() -> Option(Credentials)

/// Only the trusted HTTPS transport should receive the header list.
pub type Transport(response) =
  fn(RequestRecord, List(#(String, String)), BitArray) ->
    Result(response, ProviderFailure)

/// Progress for a single Claude response on the signed runtime endpoint.
pub opaque type ClaudeStream {
  /// Retain partial transport frames and private Messages content together.
  ClaudeStream(stream: Stream(State, ModelResponse))
}

/// Client tool settings accepted by the model.
pub type ToolSupport {
  /// The model rejects tool definitions.
  WithoutTools
  /// The model accepts ordinary definitions only.
  OrdinaryTools
  /// The model also supports strict schemas.
  StrictTools
}

/// Choose the protocol for each model or inference profile.
pub type ModelFormat {
  /// Use the native streamed Claude Messages operation.
  ClaudeMessages
  /// Provide the exact model-specific additional fields for each effort.
  /// Return an error when the model cannot express the requested effort.
  ConverseMessages(
    fields: fn(Effort) -> Result(List(#(String, Json)), RequestFault),
  )
}

/// Supply actual model capabilities for this endpoint. The adapter never
/// guesses them from the model ID or sets a context size itself.
pub type Profile {
  /// Declare explicit checkpoint support separately from automatic caching.
  Profile(
    format: ModelFormat,
    context_tokens: Int,
    tools: ToolSupport,
    structured_output: Bool,
    checkpoints: Bool,
  )
}

/// One successful, private HTTP response. Map HTTP failures before opening it.
pub type ResponseBody {
  /// Read returns None at a clean EOF. The adapter closes this response once.
  /// Supply the actual AWS request ID for Converse.
  ResponseBody(
    request_id: String,
    read: fn() -> Result(Option(BitArray), ProviderFailure),
    close: fn() -> Nil,
  )
}

/// Application-owned endpoint, model registry and trusted HTTPS transport.
pub type Runtime {
  /// Resolve the clock and credentials at dispatch. No automatic retries.
  Runtime(
    host: String,
    region: String,
    at: fn() -> Timestamp,
    credentials: CredentialSource,
    profile: fn(String) -> Profile,
    send: Transport(ResponseBody),
  )
}

/// Wrap the current AWS access key and secret without consulting the environment.
///
/// ### Pass temporary keys to a trusted transport <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/sign_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/bedrock.{
///   type Request, type Transport, create_credentials, run_signed_request,
///   set_session_token,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import gleam/option.{Some}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn sign_request(
///   request: Request,
///   at: Timestamp,
///   access: String,
///   secret: String,
///   token: String,
///   send: Transport(response),
/// ) -> Result(response, ProviderFailure) {
///   let identity =
///     create_credentials(access_key_id: access, secret_access_key: secret)
///     |> set_session_token(token)
///   run_signed_request(request, at:, credentials: fn() { Some(identity) }, send:)
/// }
/// ```
pub fn create_credentials(
  access_key_id access: String,
  secret_access_key secret: String,
) -> Credentials {
  Credentials(access, secret, None)
}

/// Attach the session token for this exact pair of temporary keys.
///
/// ### Pass temporary keys to a trusted transport <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/sign_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/bedrock.{
///   type Request, type Transport, create_credentials, run_signed_request,
///   set_session_token,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import gleam/option.{Some}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn sign_request(
///   request: Request,
///   at: Timestamp,
///   access: String,
///   secret: String,
///   token: String,
///   send: Transport(response),
/// ) -> Result(response, ProviderFailure) {
///   let identity =
///     create_credentials(access_key_id: access, secret_access_key: secret)
///     |> set_session_token(token)
///   run_signed_request(request, at:, credentials: fn() { Some(identity) }, send:)
/// }
/// ```
pub fn set_session_token(
  credentials: Credentials,
  token: String,
) -> Credentials {
  Credentials(..credentials, token: Some(token))
}

/// Sign and pass one request to the supplied transport. Resolve role keys
/// in the harness. Never record the header list or forward it to another host.
///
/// ### Pass temporary keys to a trusted transport <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/sign_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/bedrock.{
///   type Request, type Transport, create_credentials, run_signed_request,
///   set_session_token,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import gleam/option.{Some}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn sign_request(
///   request: Request,
///   at: Timestamp,
///   access: String,
///   secret: String,
///   token: String,
///   send: Transport(response),
/// ) -> Result(response, ProviderFailure) {
///   let identity =
///     create_credentials(access_key_id: access, secret_access_key: secret)
///     |> set_session_token(token)
///   run_signed_request(request, at:, credentials: fn() { Some(identity) }, send:)
/// }
/// ```
pub fn run_signed_request(
  request: Request,
  at at: Timestamp,
  credentials load: CredentialSource,
  send send: Transport(response),
) -> Result(response, ProviderFailure) {
  let action = operation_to_string(request.operation)
  use target <- try(build_target(
    request.host,
    request.region,
    request.model_id,
    action,
    request.body,
  ))
  use identity <- try(require_credentials(load()))
  use headers <- try(build_headers(
    target,
    identity.access,
    identity.secret,
    identity.token,
    at,
  ))
  send(create_record(target), headers, request.body)
}

/// Use the actual model ID, profile ID or ARN. Select the wire format explicitly.
///
/// ### Prepare a Claude request for Bedrock <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bedrock_claude.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/bedrock.{
///   type Request, create_bedrock_model, create_claude_request,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/message.{UserMessage, UserText}
/// import dream_agent/provider.{
///   type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
/// }
/// import gleam/option.{None}
///
/// pub fn bedrock_claude(
///   model_id: String,
///   host: String,
///   region: String,
///   effort: Effort,
///   tokens: Int,
/// ) -> Result(Request, ProviderFailure) {
///   ModelRequest(
///     reference: "first",
///     model: create_bedrock_model(model_id),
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
///   |> create_claude_request(host:, region:)
/// }
/// ```
pub fn create_bedrock_model(id: String) -> Model {
  Model(get_provider_name(Bedrock), id, ModelOptions([]))
}

/// Build the streamed Claude request for run_signed_request. Select a model
/// supporting the requested effort, structured output and checkpoint features.
///
/// ### Prepare a Claude request for Bedrock <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bedrock_claude.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/bedrock.{
///   type Request, create_bedrock_model, create_claude_request,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/message.{UserMessage, UserText}
/// import dream_agent/provider.{
///   type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
/// }
/// import gleam/option.{None}
///
/// pub fn bedrock_claude(
///   model_id: String,
///   host: String,
///   region: String,
///   effort: Effort,
///   tokens: Int,
/// ) -> Result(Request, ProviderFailure) {
///   ModelRequest(
///     reference: "first",
///     model: create_bedrock_model(model_id),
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
///   |> create_claude_request(host:, region:)
/// }
/// ```
pub fn create_claude_request(
  request: ModelRequest,
  host host: String,
  region region: String,
) -> Result(Request, ProviderFailure) {
  use body <- try(serialize_body(request, Bedrock))
  Ok(Request(
    host,
    region,
    request.model.id,
    InvokeModelStream,
    from_string(body),
  ))
}

/// Start reading one successful streaming HTTP response. Keep events private.
///
/// ### Read Claude message events from Bedrock <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/streamed_bedrock_claude.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/bedrock.{
///   apply_claude_chunk, create_claude_stream, get_claude_response,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/provider.{type ModelEvent, type ModelResponse}
/// import gleam/erlang/process.{type Subject}
/// import gleam/list.{try_fold}
/// import gleam/result.{try}
///
/// pub fn streamed_bedrock_claude(
///   chunks: List(BitArray),
///   events: Subject(ModelEvent),
/// ) -> Result(ModelResponse, ProviderFailure) {
///   let stream = create_claude_stream(events:)
///   use final <- try(try_fold(chunks, stream, apply_claude_chunk))
///   get_claude_response(final)
/// }
/// ```
pub fn create_claude_stream(
  events events: Subject(ModelEvent),
) -> ClaudeStream {
  ClaudeStream(create_stream(
    create_state(events, Bedrock),
    handle: apply_claude_event,
  ))
}

/// Supply bytes in order and abandon the stream on failure.
///
/// ### Read Claude message events from Bedrock <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/streamed_bedrock_claude.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/bedrock.{
///   apply_claude_chunk, create_claude_stream, get_claude_response,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/provider.{type ModelEvent, type ModelResponse}
/// import gleam/erlang/process.{type Subject}
/// import gleam/list.{try_fold}
/// import gleam/result.{try}
///
/// pub fn streamed_bedrock_claude(
///   chunks: List(BitArray),
///   events: Subject(ModelEvent),
/// ) -> Result(ModelResponse, ProviderFailure) {
///   let stream = create_claude_stream(events:)
///   use final <- try(try_fold(chunks, stream, apply_claude_chunk))
///   get_claude_response(final)
/// }
/// ```
pub fn apply_claude_chunk(
  stream: ClaudeStream,
  bytes: BitArray,
) -> Result(ClaudeStream, ProviderFailure) {
  map(apply_chunk(stream.stream, bytes), ClaudeStream)
}

/// At transport EOF, require both a complete frame and a valid message stop.
///
/// ### Read Claude message events from Bedrock <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/streamed_bedrock_claude.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/bedrock.{
///   apply_claude_chunk, create_claude_stream, get_claude_response,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/provider.{type ModelEvent, type ModelResponse}
/// import gleam/erlang/process.{type Subject}
/// import gleam/list.{try_fold}
/// import gleam/result.{try}
///
/// pub fn streamed_bedrock_claude(
///   chunks: List(BitArray),
///   events: Subject(ModelEvent),
/// ) -> Result(ModelResponse, ProviderFailure) {
///   let stream = create_claude_stream(events:)
///   use final <- try(try_fold(chunks, stream, apply_claude_chunk))
///   get_claude_response(final)
/// }
/// ```
pub fn get_claude_response(
  stream: ClaudeStream,
) -> Result(ModelResponse, ProviderFailure) {
  get_stream_result(stream.stream)
}

/// Create a provider for the common request and admission interfaces.
///
/// ### Connect a Bedrock transport to a provider <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bedrock_provider.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/bedrock.{type Runtime, create_bedrock_provider}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/provider.{
///   type ModelEvent, type ModelReceipt, type ModelRequest, run_request,
/// }
/// import dream_errors.{type Error}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn bedrock_provider(
///   request: ModelRequest,
///   runtime: Runtime,
///   events: Subject(ModelEvent),
/// ) -> Result(ModelReceipt, Error(AgentError)) {
///   let provider = create_bedrock_provider(runtime)
///   run_request(request, provider, events:)
/// }
/// ```
pub fn create_bedrock_provider(runtime: Runtime) -> Provider {
  // Provider stores both callbacks for future model selection and dispatch.
  provider(
    name: get_provider_name(Bedrock),
    settings: create_settings(),
    send: fn(_, request, events) { run_model(request, runtime, events) },
    describe: fn(id) { get_capabilities(runtime, id) },
  )
}

/// Configure the Titan Text Embeddings V2 float response contract.
/// Each input requires its own signed InvokeModel request. An error stops
/// the batch without undoing usage already recorded for earlier inputs.
///
/// ### Configure Titan embeddings <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/titan_vectors.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/bedrock.{type EmbeddingService, create_bedrock_embedding}
/// import dream_agent/embedder.{type Embedder}
/// import gleam/option.{type Option}
///
/// pub fn vectors(
///   size: Int,
///   normalize: Bool,
/// ) -> Option(Embedder(EmbeddingService)) {
///   create_bedrock_embedding(
///     "amazon.titan-embed-text-v2:0",
///     dimensions: size,
///     normalize:,
///   )
/// }
/// ```
pub fn create_bedrock_embedding(
  model: String,
  dimensions dimensions: Int,
  normalize normalize: Bool,
) -> Option(Embedder(EmbeddingService)) {
  create_embedder(
    fn(service, documents) {
      run_embeddings(documents, service, model, dimensions, normalize)
    },
    dimensions:,
  )
  |> option.map(set_document_requests)
}

fn run_embeddings(documents, service, model, dimensions, normalize) {
  documents
  |> index_map(index_document)
  |> try_map(run_embedding(_, service, model, dimensions, normalize))
}

fn index_document(document, index) {
  #(document, index)
}

fn run_embedding(
  entry,
  service: EmbeddingService,
  model,
  dimensions,
  normalize,
) {
  let #(document, index) = entry
  let body =
    object([
      #("inputText", string(document)),
      #("dimensions", int(dimensions)),
      #("normalize", bool(normalize)),
    ])
    |> to_string
    |> from_string
  let request = Request(service.host, service.region, model, InvokeModel, body)
  use save <- try(service.admit(model, index))
  use raw <- try(
    run_signed_request(
      request,
      at: service.at(),
      credentials: service.credentials,
      send: service.send,
    )
    |> map_error(embedding_error),
  )
  use data <- try(parse_bits(raw, dynamic) |> map_error(invalid_embedding))
  use count <- try(
    run(data, field("inputTextTokenCount", decode.int, success))
    |> map_error(invalid_embedding),
  )
  use Nil <- try(save_tokens(save, count))
  let coordinate = one_of(float, or: [decode.map(decode.int, to_float)])
  use values <- try(
    run(data, field("embedding", decode.list(coordinate), success))
    |> map_error(invalid_embedding),
  )
  Ok(IndexedEmbedding(index, Embedding(values)))
}

fn save_tokens(save, count) {
  case count >= 0 {
    True -> save(Usage(count, 0, 0, 0, 1, 0))
    False -> Error(invalid_embedding(Nil))
  }
}

fn invalid_embedding(_reason) {
  embedding_error(ResponseUnreadable("Invalid Titan embedding response"))
}

fn embedding_error(failure) {
  create_error(ProviderFailed(get_provider_name(Bedrock), failure))
}

fn require_credentials(
  credentials: Option(Credentials),
) -> Result(Credentials, ProviderFailure) {
  case credentials {
    Some(identity) -> Ok(identity)
    None -> Error(CredentialsRejected)
  }
}

fn operation_to_string(operation: Operation) -> String {
  case operation {
    InvokeModel -> "invoke"
    InvokeModelStream -> "invoke-with-response-stream"
    Converse -> "converse"
    ConverseStream -> "converse-stream"
  }
}

fn create_record(target: Target) -> RequestRecord {
  RequestRecord("POST", target.host, target.path, target.region, target.digest)
}

fn apply_claude_event(
  state: State,
  event: Event,
) -> Result(StreamStep(State, ModelResponse), ProviderFailure) {
  use body <- try(parse_model_chunk(event))
  use #(_, payload) <- try(parse_message(body))
  route_event(state, payload)
}

fn get_capabilities(runtime: Runtime, id: String) -> Capabilities {
  let profile = runtime.profile(id)
  Capabilities(
    context_tokens: profile.context_tokens,
    forced_tool_use: False,
    structured_output: profile.structured_output,
    automatic_cache: False,
    server_compaction: False,
    holds_state: False,
  )
}

fn run_model(
  input: ModelRequest,
  runtime: Runtime,
  events: Subject(ModelEvent),
) -> Result(ModelResponse, ProviderFailure) {
  let profile = runtime.profile(input.model.id)
  let support =
    Support(
      profile.tools != WithoutTools,
      profile.tools == StrictTools,
      profile.checkpoints,
      profile.structured_output,
    )
  use Nil <- try(validate_request(input, support))
  use request <- try(build_request(input, runtime, profile.format))
  use response <- try(run_signed_request(
    request,
    at: runtime.at(),
    credentials: runtime.credentials,
    send: runtime.send,
  ))
  let result = handle_response(response, events, profile.format)
  response.close()
  result
}

fn build_request(
  input: ModelRequest,
  runtime: Runtime,
  format: ModelFormat,
) -> Result(Request, ProviderFailure) {
  case format {
    ClaudeMessages ->
      create_claude_request(input, host: runtime.host, region: runtime.region)
    ConverseMessages(fields) -> {
      use values <- try(fields(input.effort) |> map_error(InvalidRequest))
      use body <- try(converse_request.serialize_body(input, values))
      Ok(Request(
        runtime.host,
        runtime.region,
        input.model.id,
        ConverseStream,
        body,
      ))
    }
  }
}

fn handle_response(
  response: ResponseBody,
  events: Subject(ModelEvent),
  format: ModelFormat,
) -> Result(ModelResponse, ProviderFailure) {
  case format, response.request_id {
    ClaudeMessages, _ ->
      run_stream(response, create_claude_stream(events:).stream)
    ConverseMessages(_), "" ->
      Error(ResponseUnreadable("Missing Bedrock request ID"))
    ConverseMessages(_), id ->
      run_stream(
        response,
        create_stream(converse.create_state(id, events), handle: apply_event),
      )
  }
}

fn run_stream(
  response: ResponseBody,
  stream: Stream(state, ModelResponse),
) -> Result(ModelResponse, ProviderFailure) {
  use chunk <- try(response.read())
  case chunk {
    None -> get_stream_result(stream)
    Some(bytes) -> {
      use next <- try(apply_chunk(stream, bytes))
      run_stream(response, next)
    }
  }
}
