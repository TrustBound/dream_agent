//// Match an MCP sign-in to the trusted adapter's original request.
//// No tokens, browser state secrets or authorization codes belong here.

import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  type McpFailure, AuthorizationBindingChanged, AuthorizationIssuerChanged,
  AuthorizationIssuerMissing, AuthorizationIssuerUnlisted,
  AuthorizationResourceChanged,
}
import dream_agent/outcome.{McpFailed}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}
import gleam/list.{contains}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

/// Reference to the adapter's private, single-use sign-in record.
pub type SignInId {
  /// Never use the browser state secret as this reference.
  SignInId(Uuid)
}

/// Exact protected resource identifier used to request metadata.
pub type Resource {
  /// Preserve the entire resource path.
  Resource(String)
}

/// Authorization server identifier from trusted configuration or discovery.
pub type Issuer {
  /// Compare decoded values without URL rewriting.
  Issuer(String)
}

/// Client registration at the selected issuer.
pub type ClientId {
  /// The public client identifier, never a secret.
  ClientId(String)
}

/// Canonical trusted values bound to a private sign-in transaction.
pub type Binding {
  /// Use a safe configured server label and the authenticated account.
  Binding(
    sign_in: SignInId,
    server: String,
    organization: String,
    account: String,
    resource: Resource,
    issuer: Issuer,
    client_id: ClientId,
    redirect_uri: String,
    token_endpoint: String,
  )
}

/// Facts from the protected resource and selected authorization server.
pub type Metadata {
  /// The adapter validates the documents and endpoint safety before use.
  Metadata(
    resource: Resource,
    authorization_servers: List(Issuer),
    issuer: Issuer,
    token_endpoint: String,
    advertises_issuer: Bool,
  )
}

/// A checked request awaiting a correlated browser response.
pub opaque type Pending {
  Pending(binding: Binding, advertises_issuer: Bool)
}

/// Supply only after verifying state and the successful response envelope.
pub type Callback {
  /// Resolve current identity, registration and target independently. Use
  /// the issuer parameter decoded once from the actual browser response.
  Callback(current: Binding, issuer: Option(Issuer))
}

/// Match both documents against the selected connection before redirect.
/// A match neither authenticates the account nor permits token exchange.
///
/// ### Check an MCP sign-in before exchanging the code <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_binding.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/oauth.{
///   type Binding, type Callback, type Metadata, type Pending, validate_callback,
///   validate_metadata,
/// }
/// import dream_errors.{type Error}
///
/// pub fn check_discovery(
///   binding: Binding,
///   metadata: Metadata,
/// ) -> Result(Pending, Error(AgentError)) {
///   validate_metadata(binding, metadata)
/// }
///
/// pub fn check_return(
///   pending: Pending,
///   callback: Callback,
/// ) -> Result(Binding, Error(AgentError)) {
///   validate_callback(pending, callback)
/// }
/// ```
pub fn validate_metadata(
  binding: Binding,
  metadata: Metadata,
) -> Result(Pending, Error(AgentError)) {
  use _ <- try(require_match(
    binding.resource == metadata.resource,
    binding,
    AuthorizationResourceChanged,
  ))
  use _ <- try(require_match(
    contains(metadata.authorization_servers, binding.issuer),
    binding,
    AuthorizationIssuerUnlisted,
  ))
  use _ <- try(require_match(
    binding.issuer == metadata.issuer,
    binding,
    AuthorizationIssuerChanged,
  ))
  use _ <- try(require_match(
    binding.token_endpoint == metadata.token_endpoint,
    binding,
    AuthorizationBindingChanged,
  ))
  Ok(Pending(binding, metadata.advertises_issuer))
}

/// Check the returned issuer and live binding before exchanging the code.
/// The trusted adapter must consume the matching state once, validate the
/// redirect, finish PKCE and verify the token response separately.
///
/// ### Check an MCP sign-in before exchanging the code <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_binding.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/oauth.{
///   type Binding, type Callback, type Metadata, type Pending, validate_callback,
///   validate_metadata,
/// }
/// import dream_errors.{type Error}
///
/// pub fn check_discovery(
///   binding: Binding,
///   metadata: Metadata,
/// ) -> Result(Pending, Error(AgentError)) {
///   validate_metadata(binding, metadata)
/// }
///
/// pub fn check_return(
///   pending: Pending,
///   callback: Callback,
/// ) -> Result(Binding, Error(AgentError)) {
///   validate_callback(pending, callback)
/// }
/// ```
pub fn validate_callback(
  pending: Pending,
  callback: Callback,
) -> Result(Binding, Error(AgentError)) {
  let binding = pending.binding
  use _ <- try(require_match(
    binding == callback.current,
    binding,
    AuthorizationBindingChanged,
  ))
  use _ <- try(validate_issuer(callback.issuer, pending))
  Ok(binding)
}

fn validate_issuer(
  issuer: Option(Issuer),
  pending: Pending,
) -> Result(Nil, Error(AgentError)) {
  case issuer {
    Some(actual) ->
      require_match(
        actual == pending.binding.issuer,
        pending.binding,
        AuthorizationIssuerChanged,
      )
    None ->
      require_match(
        !pending.advertises_issuer,
        pending.binding,
        AuthorizationIssuerMissing,
      )
  }
}

fn require_match(
  matches: Bool,
  binding: Binding,
  reason: McpFailure,
) -> Result(Nil, Error(AgentError)) {
  case matches {
    True -> Ok(Nil)
    False ->
      Error(
        agent_error_to_dream_error(AgentError(
          None,
          None,
          McpFailed(binding.server, reason),
        )),
      )
  }
}
