//// Sign a Bedrock runtime POST for a trusted transport. A recording can
//// keep the request identity without including any authentication headers.

import dream_agent/bedrock_stream.{
  type Event, type Stream, apply_chunk, create_stream, get_stream_result,
  parse_model_chunk,
}
import dream_agent/failure.{type ProviderFailure, CredentialsRejected}
import dream_agent/internal/anthropic/binding.{Bedrock, get_provider_name}
import dream_agent/internal/anthropic/events.{parse_message}
import dream_agent/internal/anthropic/request.{serialize_body}
import dream_agent/internal/anthropic/response.{
  type State, create_state, route_event,
}
import dream_agent/internal/bedrock/signing.{
  type Target, build_headers, build_target,
}
import dream_agent/provider.{
  type Model, type ModelEvent, type ModelRequest, type ModelResponse,
  type StreamStep, Model, ModelOptions,
}
import gleam/bit_array.{from_string}
import gleam/erlang/process.{type Subject}
import gleam/option.{type Option, None, Some}
import gleam/result.{map, try}
import gleam/time/timestamp.{type Timestamp}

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
