//// Sign a Bedrock runtime POST for a trusted transport. A recording can
//// keep the request identity without including any authentication headers.

import dream_agent/failure.{type ProviderFailure, CredentialsRejected}
import dream_agent/internal/bedrock/signing.{
  type Target, build_headers, build_target,
}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}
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
