//// Match an MCP sign-in to the trusted adapter's original request.
//// Keep credentials, authorization codes and browser state inside trusted adapters.

import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  type McpFailure, AuthorizationBindingChanged, AuthorizationExchangeCrashed,
  AuthorizationIssuerChanged, AuthorizationIssuerMissing,
  AuthorizationIssuerUnlisted, AuthorizationRefused,
  AuthorizationResourceChanged, BrowserSessionChanged, BrowserStateChanged,
  GrantBindingChanged, GrantScopesChanged, InvalidAuthorizationQuery,
  InvalidAuthorizationResponse, InvalidCodeVerifier, InvalidIssuerLocation,
  InvalidPacket, InvalidResourceLocation, InvalidTokenResponse,
  MissingBrowserState, RepeatedAuthorizationParameter, ResourceDiscoveryCrashed,
  ServerDiscoveryCrashed, StateConsumptionCrashed,
}
import dream_agent/internal/agent/callback.{run_guarded}
import dream_agent/internal/crypto/digest.{build_hash}
import dream_agent/internal/mcp/challenge.{
  type Entry, Encoded, Parameters, parse_headers,
}
import dream_agent/internal/mcp/json_rpc.{parse_document}
import dream_agent/outcome.{McpFailed}
import dream_errors.{type Error}
import dream_json/json_decoders.{optional_field_decoder}
import dream_uuid.{type Uuid}
import gleam/bit_array.{base64_url_encode, byte_size, from_string}
import gleam/dict.{type Dict, get, has_key, insert, new}
import gleam/dynamic/decode.{
  type Decoder, bool, failure, field, int, list, map, optional_field, run,
  string, success, then,
}
import gleam/list.{contains, map as map_list, try_fold}
import gleam/option.{type Option, None, Some, from_result}
import gleam/result.{map_error, replace_error, try}
import gleam/set.{type Set, from_list as scope_set}
import gleam/string.{contains as contains_text, drop_end, ends_with, split}
import gleam/uri.{
  type Uri, Uri, parse as parse_uri, parse_query, to_string as uri_to_string,
}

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

/// Stable reference to a stored OAuth grant. Never put token bytes here.
pub type CredentialId {
  /// The identifier recorded in the selected organization's credential store.
  CredentialId(Uuid)
}

/// Exact credential identity corresponding to the application-sealed grant.
pub type CredentialBinding {
  /// The scopes are a case-sensitive set. Match all fields on each read.
  CredentialBinding(
    id: CredentialId,
    organization: String,
    account: String,
    resource: Resource,
    issuer: Issuer,
    client_id: ClientId,
    scopes: Set(String),
  )
}

/// An authenticated grant and private adapter handle for one send.
pub type Credential(handle) {
  /// Obtain this binding from authenticated storage, never by copying
  /// the requested identity onto an unchecked handle.
  Credential(binding: CredentialBinding, handle: handle)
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

/// Private callback state. Never log the value.
pub type BrowserState {
  /// Verify this secret against the bound browser session and consume once.
  BrowserState(String)
}

/// A reference to the authenticated browser session, never its cookie.
pub type BrowserSessionId {
  /// Match the server-side session in the pending sign-in record.
  BrowserSessionId(Uuid)
}

/// Private state recovered from authenticated storage under lock.
pub type StoredState {
  /// Use the original binding and browser session from before the redirect.
  /// Keep the secret and this whole value out of logs and diagnostics.
  StoredState(binding: Binding, session: BrowserSessionId, secret: BrowserState)
}

/// Private, decoded OAuth authorization code.
pub type AuthorizationCode {
  /// Supply only to the trusted exchange adapter.
  AuthorizationCode(String)
}

/// The adapter's private, independently generated and validated PKCE secret.
pub type CodeVerifier {
  /// Keep the original verifier in authenticated storage for redemption.
  CodeVerifier(String)
}

/// Private proof from the trusted consumer after committed state consumption.
/// Recover the original binding and its validated PKCE verifier together.
pub type StoredVerifier {
  /// Never reconstruct the binding from the return URL.
  StoredVerifier(binding: Binding, secret: String)
}

/// Private POST for the trusted token transport. The body contains secrets.
pub type TokenRequest {
  /// Send the body as application/x-www-form-urlencoded over authenticated TLS.
  TokenRequest(endpoint: String, body: String)
}

/// Private standard fields from the token endpoint. No authority is implied.
pub type TokenResponse {
  /// Preserve omitted values. The adapter checks the token type, granted
  /// scopes and lifetime before sealing a credential. Never log this record.
  TokenResponse(
    access_token: String,
    token_type: String,
    refresh_token: Option(String),
    scope: Option(String),
    expires_in: Option(Int),
  )
}

/// Trusted operations for an authenticated callback endpoint.
pub type SignInAdapter(proof, receipt) {
  /// Consume state atomically against the binding and authenticated session.
  /// Exchange with the original PKCE verifier and return a safe receipt.
  /// Neither operation may put secrets into returned errors.
  SignInAdapter(
    consume: fn(Binding, BrowserState) -> Result(proof, Error(AgentError)),
    exchange: fn(Binding, proof, AuthorizationCode) ->
      Result(receipt, Error(AgentError)),
  )
}

/// A private WWW-Authenticate challenge. Scheme and parameter names are
/// lowercased. Values retain their original case and decoded quoted text.
pub type Challenge {
  /// Inspect resource_metadata and scope on the selected challenge only.
  Challenge(scheme: String, parameters: Dict(String, String))
  /// Preserve an opaque token68 value, including any padding.
  TokenChallenge(scheme: String, token: String)
}

/// Fetch metadata through the harness's trusted transport. Supply approved
/// endpoints and transport policy through services. Send no user credentials.
pub type Discovery(services) {
  /// Resolve the challenge for the requested resource first. Read server
  /// metadata only for the preselected issuer after checking membership.
  Discovery(
    services: services,
    read_resource: fn(Resource, services) -> Result(String, Error(AgentError)),
    read_server: fn(Issuer, services) -> Result(String, Error(AgentError)),
  )
}

type ResourceDocument {
  ResourceDocument(resource: Resource, issuers: List(Issuer))
}

type ServerDocument {
  ServerDocument(
    issuer: Issuer,
    token_endpoint: String,
    advertisement: Option(Bool),
  )
}

type Answer {
  Granted(AuthorizationCode)
  Refused
}

/// Build the unencoded authorization fields for the checked sign-in.
/// Provide fresh browser state and a securely generated RFC 7636 verifier.
/// Check for 43 to 128 ASCII letters, digits or characters from `-._~` before hashing.
/// The S256 challenge can travel to the issuer. The verifier stays private.
/// Authorize the endpoint, add applicable scopes and encode the fields once.
///
/// ### Prepare the authorization fields before the browser redirect <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_authorization.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/oauth.{
///   type BrowserState, type CodeVerifier, type Pending, build_authorization_fields,
/// }
/// import dream_errors.{type Error}
///
/// pub fn authorization_fields(
///   pending: Pending,
///   state: BrowserState,
///   verifier: CodeVerifier,
/// ) -> Result(List(#(String, String)), Error(AgentError)) {
///   build_authorization_fields(pending, state:, verifier:)
/// }
/// ```
pub fn build_authorization_fields(
  pending: Pending,
  state state: BrowserState,
  verifier verifier: CodeVerifier,
) -> Result(List(#(String, String)), Error(AgentError)) {
  let BrowserState(value) = state
  use _ <- try(require_match(value != "", pending.binding, MissingBrowserState))
  let ClientId(client) = pending.binding.client_id
  let Resource(resource) = pending.binding.resource
  let CodeVerifier(secret) = verifier
  use _ <- try(validate_verifier(secret, pending.binding))
  let challenge = base64_url_encode(build_hash(from_string(secret)), False)
  Ok([
    #("response_type", "code"),
    #("client_id", client),
    #("redirect_uri", pending.binding.redirect_uri),
    #("resource", resource),
    #("state", value),
    #("code_challenge", challenge),
    #("code_challenge_method", "S256"),
  ])
}

/// Prepare a public client's authorization code exchange inside the trusted
/// adapter. Check the stored verifier's binding against the live callback.
/// Recheck RFC 7636 syntax before encoding the proof. This function neither
/// consumes state nor sends a request. Never log the request or proof.
///
/// ### Prepare a private authorization code exchange <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_token_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/oauth.{
///   type AuthorizationCode, type Binding, type StoredVerifier, type TokenRequest,
///   build_token_request,
/// }
/// import dream_errors.{type Error}
///
/// pub fn prepare_exchange(
///   current: Binding,
///   proof: StoredVerifier,
///   code: AuthorizationCode,
/// ) -> Result(TokenRequest, Error(AgentError)) {
///   build_token_request(proof, current:, code:)
/// }
/// ```
pub fn build_token_request(
  proof: StoredVerifier,
  current current: Binding,
  code code: AuthorizationCode,
) -> Result(TokenRequest, Error(AgentError)) {
  use _ <- try(require_match(
    proof.binding == current,
    current,
    AuthorizationBindingChanged,
  ))
  use _ <- try(validate_verifier(proof.secret, current))
  let ClientId(client) = current.client_id
  let Resource(resource) = current.resource
  let AuthorizationCode(value) = code
  let body =
    build_form([
      #("grant_type", "authorization_code"),
      #("client_id", client),
      #("redirect_uri", current.redirect_uri),
      #("resource", resource),
      #("code", value),
      #("code_verifier", proof.secret),
    ])
  Ok(TokenRequest(current.token_endpoint, body))
}

/// Decode a successful JSON token response inside the trusted transport.
/// Check HTTP status, media type and endpoint first. Supply a safe server
/// label. This parses fields only. Validate the grant before storing it.
/// Keep the body and result out of diagnostics, public events and model input.
///
/// ### Decode a private token endpoint success <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_token_response.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/oauth.{type TokenResponse, parse_token_response}
/// import dream_errors.{type Error}
///
/// pub fn decode_grant(
///   body: String,
///   server: String,
/// ) -> Result(TokenResponse, Error(AgentError)) {
///   parse_token_response(body, server:)
/// }
/// ```
pub fn parse_token_response(
  body: String,
  server server: String,
) -> Result(TokenResponse, Error(AgentError)) {
  use raw <- try(map_error(parse_document(body), build_server_error(server, _)))
  // Decoder details can carry private data. Expose only the response phase.
  replace_error(
    run(raw, build_token_decoder()),
    build_server_error(server, InvalidTokenResponse),
  )
}

/// Check a proposed storage binding against the authenticated exchange.
/// Supply independently resolved effective scopes in the grant. An explicit
/// response scope must match exactly as a case-sensitive set. If absent,
/// the adapter is responsible for resolving it from authoritative evidence.
/// This checks consistency only. It cannot authenticate the token or grant.
///
/// ### Check a grant before sealing the credential <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_grant.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/oauth.{
///   type Binding, type CredentialBinding, type TokenResponse,
///   validate_credential_binding,
/// }
/// import dream_errors.{type Error}
///
/// pub fn check_grant(
///   grant: CredentialBinding,
///   current: Binding,
///   response: TokenResponse,
/// ) -> Result(Nil, Error(AgentError)) {
///   validate_credential_binding(grant, current:, response:)
/// }
/// ```
pub fn validate_credential_binding(
  grant: CredentialBinding,
  current current: Binding,
  response response: TokenResponse,
) -> Result(Nil, Error(AgentError)) {
  use _ <- try(require_match(
    is_same_principal(grant, current),
    current,
    GrantBindingChanged,
  ))
  case response.scope {
    None -> Ok(Nil)
    Some(value) ->
      require_match(
        scope_set(split(value, " ")) == grant.scopes,
        current,
        GrantScopesChanged,
      )
  }
}

/// Resolve the selected challenge or use well-known resource locations.
/// The transport checks the locations before sending any request.
/// Keep the challenge and the returned locations private.
///
/// ### Locate protected resource metadata <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_resource_locations.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/oauth.{type Challenge, type Resource, get_resource_locations}
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn resource_locations(
///   resource: Resource,
///   challenge: Option(Challenge),
/// ) -> Result(List(String), Error(AgentError)) {
///   get_resource_locations(resource, challenge, server: "catalog")
/// }
/// ```
pub fn get_resource_locations(
  resource: Resource,
  challenge: Option(Challenge),
  server server: String,
) -> Result(List(String), Error(AgentError)) {
  case get_advertisement(challenge) {
    Some(location) -> Ok([location])
    None -> get_resource_fallbacks(resource, server)
  }
}

/// Return OAuth and OpenID discovery locations in protocol order.
/// Use this inside the server reader after validating issuer membership.
/// The trusted transport authorizes each location before fetching it.
///
/// ### Locate metadata for a selected issuer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_issuer_locations.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/oauth.{type Issuer, get_issuer_locations}
/// import dream_errors.{type Error}
///
/// pub fn issuer_locations(
///   issuer: Issuer,
/// ) -> Result(List(String), Error(AgentError)) {
///   get_issuer_locations(issuer, server: "catalog")
/// }
/// ```
pub fn get_issuer_locations(
  issuer: Issuer,
  server server: String,
) -> Result(List(String), Error(AgentError)) {
  let Issuer(identifier) = issuer
  use address <- try(parse_location(identifier, server, InvalidIssuerLocation))
  case address.query {
    Some(_) -> Error(build_server_error(server, InvalidIssuerLocation))
    None -> Ok(build_issuer_locations(address))
  }
}

/// Parse the WWW-Authenticate field values in received order. Supply a safe
/// configured server label for errors. No challenge grants network access.
/// Keep these values out of logs, events and model input.
///
/// ### Read all authentication challenges on a private connection <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_challenges.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/oauth.{type Challenge, parse_challenges}
/// import dream_errors.{type Error}
///
/// pub fn read_challenges(
///   headers: List(String),
///   server: String,
/// ) -> Result(List(Challenge), Error(AgentError)) {
///   parse_challenges(headers, server:)
/// }
/// ```
pub fn parse_challenges(
  headers: List(String),
  server server: String,
) -> Result(List(Challenge), Error(AgentError)) {
  case parse_headers(headers) {
    Ok(entries) -> Ok(map_list(entries, entry_to_challenge))
    Error(reason) -> Error(build_server_error(server, reason))
  }
}

/// Check both metadata documents against a trusted sign-in binding.
/// The transport validates URLs, redirects, media types and endpoint policy.
/// The caller checks authorization capabilities before opening a browser.
///
/// ### Discover sign-in metadata through a trusted transport <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_discovery.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/oauth.{
///   type Binding, type Discovery, type Pending, load_sign_in,
/// }
/// import dream_errors.{type Error}
///
/// pub fn discover_sign_in(
///   binding: Binding,
///   discovery: Discovery(services),
/// ) -> Result(Pending, Error(AgentError)) {
///   load_sign_in(binding, discovery)
/// }
/// ```
pub fn load_sign_in(
  binding: Binding,
  discovery: Discovery(services),
) -> Result(Pending, Error(AgentError)) {
  use resource <- try(load_document(
    binding,
    discovery.read_resource,
    binding.resource,
    discovery.services,
    build_resource_document(),
    ResourceDiscoveryCrashed,
  ))
  use _ <- try(validate_resource(binding, resource))
  use server <- try(load_document(
    binding,
    discovery.read_server,
    binding.issuer,
    discovery.services,
    build_server_document(),
    ServerDiscoveryCrashed,
  ))
  validate_server(
    binding,
    server.issuer,
    server.token_endpoint,
    server.advertisement == Some(True),
  )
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
  use _ <- try(validate_resource(
    binding,
    ResourceDocument(metadata.resource, metadata.authorization_servers),
  ))
  validate_server(
    binding,
    metadata.issuer,
    metadata.token_endpoint,
    metadata.advertises_issuer,
  )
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

/// Check the independently loaded binding, authenticated session and decoded
/// state inside the consumer's transaction. A match does not consume state.
/// Commit consumption before returning a proof to the exchange adapter.
///
/// ### Verify a return against the original browser session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/browser_state.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/oauth.{
///   type Binding, type BrowserSessionId, type BrowserState, type StoredState,
///   validate_browser_state,
/// }
/// import dream_errors.{type Error}
///
/// pub fn check_browser(
///   stored: StoredState,
///   current: Binding,
///   session: BrowserSessionId,
///   returned: BrowserState,
/// ) -> Result(Nil, Error(AgentError)) {
///   validate_browser_state(stored, current:, session:, returned:)
/// }
/// ```
pub fn validate_browser_state(
  stored: StoredState,
  current current: Binding,
  session session: BrowserSessionId,
  returned returned: BrowserState,
) -> Result(Nil, Error(AgentError)) {
  use _ <- try(require_match(
    stored.binding == current,
    stored.binding,
    AuthorizationBindingChanged,
  ))
  use _ <- try(require_match(
    stored.session == session,
    stored.binding,
    BrowserSessionChanged,
  ))
  let BrowserState(expected) = stored.secret
  let BrowserState(actual) = returned
  use _ <- try(require_match(actual != "", stored.binding, MissingBrowserState))
  require_match(
    is_same_secret(from_string(expected), from_string(actual)),
    stored.binding,
    BrowserStateChanged,
  )
}

/// Handle the raw query from the registered redirect after authenticating
/// the session and verifying the redirect URI. Keep this boundary private.
/// An error response consumes validated state but never triggers exchange.
/// An uncertain exchange needs reconciliation by the trusted adapter.
///
/// ### Handle a browser return privately <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/oauth_return.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/oauth.{
///   type Binding, type Pending, type SignInAdapter, handle_callback,
/// }
/// import dream_errors.{type Error}
///
/// pub fn finish_sign_in(
///   pending: Pending,
///   adapter: SignInAdapter(proof, receipt),
///   connection: Binding,
///   query: String,
/// ) -> Result(receipt, Error(AgentError)) {
///   handle_callback(pending, adapter, current: connection, query:)
/// }
/// ```
pub fn handle_callback(
  pending: Pending,
  adapter: SignInAdapter(proof, receipt),
  current current: Binding,
  query query: String,
) -> Result(receipt, Error(AgentError)) {
  use fields <- try(parse_fields(query, pending.binding))
  use binding <- try(validate_callback(
    pending,
    Callback(current, find_issuer(fields)),
  ))
  use state <- try(require_state(fields, binding))
  use answer <- try(parse_answer(fields, binding))
  use permit <- try(run_private(
    adapter.consume,
    binding,
    state,
    StateConsumptionCrashed,
  ))
  case answer {
    Refused -> Error(build_error(binding, AuthorizationRefused))
    Granted(code) ->
      run_private(
        run_exchange,
        binding,
        #(adapter, permit, code),
        AuthorizationExchangeCrashed,
      )
  }
}

fn get_advertisement(challenge: Option(Challenge)) -> Option(String) {
  case challenge {
    Some(Challenge(_, fields)) -> from_result(get(fields, "resource_metadata"))
    _ -> None
  }
}

fn get_resource_fallbacks(
  resource: Resource,
  server: String,
) -> Result(List(String), Error(AgentError)) {
  let Resource(identifier) = resource
  use address <- try(parse_location(identifier, server, InvalidResourceLocation))
  let root = "/.well-known/oauth-protected-resource"
  let specific = uri_to_string(Uri(..address, path: root <> address.path))
  let shared = uri_to_string(Uri(..address, path: root, query: None))
  case specific == shared {
    True -> Ok([shared])
    False -> Ok([specific, shared])
  }
}

fn build_issuer_locations(address: Uri) -> List(String) {
  let oauth = "/.well-known/oauth-authorization-server"
  let openid = "/.well-known/openid-configuration"
  let first = uri_to_string(Uri(..address, path: oauth <> address.path))
  let second = uri_to_string(Uri(..address, path: openid <> address.path))
  case address.path {
    "" -> [first, second]
    path -> [first, second, uri_to_string(Uri(..address, path: path <> openid))]
  }
}

fn parse_location(
  identifier: String,
  server: String,
  reason: McpFailure,
) -> Result(Uri, Error(AgentError)) {
  let failure = build_server_error(server, reason)
  use address <- try(replace_error(parse_uri(identifier), failure))
  case address {
    Uri(scheme: Some(_), host: Some(host), userinfo: None, fragment: None, ..)
      if host != ""
    ->
      Ok(
        Uri(
          ..address,
          host: Some(get_discovery_host(host)),
          path: get_discovery_path(address.path),
        ),
      )
    _ -> Error(failure)
  }
}

fn get_discovery_path(path: String) -> String {
  case ends_with(path, "/") {
    True -> drop_end(path, 1)
    False -> path
  }
}

fn build_server_error(server: String, reason: McpFailure) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, McpFailed(server, reason)))
}

fn get_discovery_host(host: String) -> String {
  // The URI parser removes literal brackets and the formatter omits them.
  case contains_text(host, ":") {
    True -> "[" <> host <> "]"
    False -> host
  }
}

fn entry_to_challenge(entry: Entry) -> Challenge {
  case entry {
    Parameters(name, fields) -> Challenge(name, fields)
    Encoded(name, token) -> TokenChallenge(name, token)
  }
}

fn load_document(
  binding: Binding,
  read: fn(target, services) -> Result(String, Error(AgentError)),
  subject: target,
  services: services,
  decoder: Decoder(document),
  failure: McpFailure,
) -> Result(document, Error(AgentError)) {
  // A transport exception may include private headers. Keep the phase only.
  use result <- try(replace_error(
    run_guarded(read, subject, services),
    build_error(binding, failure),
  ))
  use body <- try(result)
  use raw <- try(map_error(parse_document(body), build_error(binding, _)))
  case run(raw, decoder) {
    Ok(value) -> Ok(value)
    Error(errors) -> Error(build_error(binding, InvalidPacket(errors)))
  }
}

fn is_same_principal(grant: CredentialBinding, current: Binding) -> Bool {
  #(
    grant.organization,
    grant.account,
    grant.issuer,
    grant.resource,
    grant.client_id,
  )
  == #(
    current.organization,
    current.account,
    current.issuer,
    current.resource,
    current.client_id,
  )
}

fn build_token_decoder() -> Decoder(TokenResponse) {
  use _ <- optional_field(
    "error",
    Nil,
    failure(Nil, "Successful token response"),
  )
  let text = then(string, validate_token_field)
  use access <- field("access_token", text)
  use kind <- field("token_type", text)
  use refresh <- optional_field_decoder("refresh_token", text)
  use scope <- optional_field_decoder("scope", text)
  use expiry <- optional_field_decoder("expires_in", int)
  success(TokenResponse(access, kind, refresh, scope, expiry))
}

fn validate_token_field(value: String) -> Decoder(String) {
  case value {
    "" -> failure("", "Nonempty token response field")
    _ -> success(value)
  }
}

fn build_resource_document() -> Decoder(ResourceDocument) {
  use resource <- field("resource", string)
  use issuers <- field("authorization_servers", list(map(string, Issuer)))
  success(ResourceDocument(Resource(resource), issuers))
}

fn build_server_document() -> Decoder(ServerDocument) {
  use issuer <- field("issuer", string)
  use endpoint <- field("token_endpoint", string)
  use advertisement <- optional_field_decoder(
    "authorization_response_iss_parameter_supported",
    bool,
  )
  success(ServerDocument(Issuer(issuer), endpoint, advertisement))
}

fn validate_resource(
  binding: Binding,
  document: ResourceDocument,
) -> Result(Nil, Error(AgentError)) {
  use _ <- try(require_match(
    binding.resource == document.resource,
    binding,
    AuthorizationResourceChanged,
  ))
  require_match(
    contains(document.issuers, binding.issuer),
    binding,
    AuthorizationIssuerUnlisted,
  )
}

fn validate_server(
  binding: Binding,
  issuer: Issuer,
  endpoint: String,
  advertised: Bool,
) -> Result(Pending, Error(AgentError)) {
  use _ <- try(require_match(
    binding.issuer == issuer,
    binding,
    AuthorizationIssuerChanged,
  ))
  use _ <- try(require_match(
    binding.token_endpoint == endpoint,
    binding,
    AuthorizationBindingChanged,
  ))
  Ok(Pending(binding, advertised))
}

fn run_exchange(
  binding: Binding,
  request: #(SignInAdapter(proof, receipt), proof, AuthorizationCode),
) -> Result(receipt, Error(AgentError)) {
  let #(adapter, permit, code) = request
  adapter.exchange(binding, permit, code)
}

fn run_private(
  handler: fn(Binding, a) -> Result(b, Error(AgentError)),
  binding: Binding,
  input: a,
  failure: McpFailure,
) -> Result(b, Error(AgentError)) {
  // Exception arguments may contain state, codes or tokens. Return only the typed failure phase.
  use reply <- try(replace_error(
    run_guarded(handler, binding, input),
    build_error(binding, failure),
  ))
  reply
}

fn parse_fields(
  query: String,
  binding: Binding,
) -> Result(Dict(String, String), Error(AgentError)) {
  use pairs <- try(replace_error(
    parse_query(query),
    build_error(binding, InvalidAuthorizationQuery),
  ))
  case try_fold(pairs, new(), add_field) {
    Ok(fields) -> Ok(fields)
    Error(reason) -> Error(build_error(binding, reason))
  }
}

fn add_field(
  fields: Dict(String, String),
  pair: #(String, String),
) -> Result(Dict(String, String), McpFailure) {
  let #(name, value) = pair
  case has_key(fields, name) {
    True -> Error(RepeatedAuthorizationParameter)
    False -> Ok(insert(fields, name, value))
  }
}

fn find_issuer(fields: Dict(String, String)) -> Option(Issuer) {
  case get(fields, "iss") {
    Ok(value) -> Some(Issuer(value))
    Error(Nil) -> None
  }
}

fn require_state(
  fields: Dict(String, String),
  binding: Binding,
) -> Result(BrowserState, Error(AgentError)) {
  case get(fields, "state") {
    Error(Nil) | Ok("") -> Error(build_error(binding, MissingBrowserState))
    Ok(value) -> Ok(BrowserState(value))
  }
}

fn parse_answer(
  fields: Dict(String, String),
  binding: Binding,
) -> Result(Answer, Error(AgentError)) {
  case get(fields, "code"), get(fields, "error") {
    Ok(value), Error(Nil) if value != "" -> Ok(Granted(AuthorizationCode(value)))
    Error(Nil), Ok(value) if value != "" -> Ok(Refused)
    _, _ -> Error(build_error(binding, InvalidAuthorizationResponse))
  }
}

fn build_error(binding: Binding, reason: McpFailure) -> Error(AgentError) {
  build_server_error(binding.server, reason)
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

// RFC 7636 section 4.1 permits ASCII only, so each valid character is one byte.
fn validate_verifier(
  secret: String,
  binding: Binding,
) -> Result(Nil, Error(AgentError)) {
  let bytes = from_string(secret)
  require_match(
    has_verifier_size(byte_size(bytes)) && is_unreserved(bytes),
    binding,
    InvalidCodeVerifier,
  )
}

fn has_verifier_size(size: Int) -> Bool {
  size >= 43 && size <= 128
}

fn is_unreserved(bytes: BitArray) -> Bool {
  case bytes {
    <<>> -> True
    <<byte, rest:bits>>
      if byte >= 65
      && byte <= 90
      || byte >= 97
      && byte <= 122
      || byte >= 48
      && byte <= 57
    -> is_unreserved(rest)
    <<"-":utf8, rest:bits>>
    | <<".":utf8, rest:bits>>
    | <<"_":utf8, rest:bits>>
    | <<"~":utf8, rest:bits>> -> is_unreserved(rest)
    _ -> False
  }
}

fn require_match(
  matches: Bool,
  binding: Binding,
  reason: McpFailure,
) -> Result(Nil, Error(AgentError)) {
  case matches {
    True -> Ok(Nil)
    False -> Error(build_error(binding, reason))
  }
}

// OTP compares equal-size binaries in constant time and raises on different
// sizes. Unequal byte counts already establish a mismatch.
fn is_same_secret(expected: BitArray, actual: BitArray) -> Bool {
  case byte_size(expected) == byte_size(actual) {
    True -> is_equal_secret(expected, actual)
    False -> False
  }
}

@external(erlang, "crypto", "hash_equals")
fn is_equal_secret(expected: BitArray, actual: BitArray) -> Bool

// All form keys and values are UTF-8 binaries, so OTP returns a binary.
@external(erlang, "uri_string", "compose_query")
fn build_form(fields: List(#(String, String))) -> String
