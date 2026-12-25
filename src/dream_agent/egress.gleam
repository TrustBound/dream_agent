//// A trusted sandbox proxy adapter. The backend must isolate the sandbox
//// from direct networking and pin each connection to the checked authority.

import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{type SandboxFailure, BackendCrashed, OperationDenied}
import dream_agent/internal/agent/callback.{run_guarded}
import dream_agent/outcome.{SandboxFailed}
import dream_agent/sandbox.{type Scope}
import dream_errors.{type Error}
import gleam/option.{None, Some}
import gleam/result.{map_error, try}
import gleam/set.{type Set, contains, from_list}

/// A request prepared by the trusted proxy from the effective destination.
/// The hostname is canonical and the route binds the exact operation.
pub type Destination(route) {
  /// No network contact or secret substitution may occur during preparation.
  Destination(host: String, route: route)
}

/// A redirect is a new request. The harness owns the decision to follow it.
pub type Reply(request, output) {
  /// Only the response approved for this sandbox may reach the caller.
  Response(output: output)
  /// The trusted transport resolves the next request against the current URL.
  Redirect(next: request)
}

/// Backend operations for a single run. Use the same canonical hostname
/// representation for preparation and configuration. Do not follow redirects
/// in the transport. Pin DNS, authority, TLS and the outgoing Host together.
pub type Transport(request, route, output) {
  /// Dispatch only the prepared route. Strip sandbox credentials before
  /// resolving a redirect. Do not expose private headers or control data.
  Transport(
    prepare: fn(Scope, request) -> Result(Destination(route), SandboxFailure),
    dispatch: fn(Scope, Destination(route)) ->
      Result(Reply(request, output), SandboxFailure),
  )
}

/// The trusted backend owns the configuration outside the sandbox.
pub opaque type Proxy(request, route, output) {
  Proxy(
    scope: Scope,
    domains: Set(String),
    transport: Transport(request, route, output),
  )
}

/// Bind a run and its exact permitted hosts. An empty list allows none.
///
/// ### Check each sandbox destination through a proxy <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/proxy_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/egress.{type Reply, type Transport, create_proxy, run_request}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/sandbox.{type Scope}
/// import dream_errors.{type Error}
///
/// pub fn proxy_request(
///   scope: Scope,
///   hosts: List(String),
///   transport: Transport(request, route, output),
///   request: request,
/// ) -> Result(Reply(request, output), Error(AgentError)) {
///   let proxy = create_proxy(scope, domains: hosts, transport:)
///   run_request(proxy, request)
/// }
/// ```
pub fn create_proxy(
  scope: Scope,
  domains domains: List(String),
  transport transport: Transport(request, route, output),
) -> Proxy(request, route, output) {
  Proxy(scope, from_list(domains), transport)
}

/// Keep typed causes private. Expose only safe messages to the sandbox.
/// Authorize each effective target before dispatch. Inspect any redirect
/// before returning it. If followed, submit it again under current policy.
///
/// ### Check each sandbox destination through a proxy <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/proxy_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/egress.{type Reply, type Transport, create_proxy, run_request}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/sandbox.{type Scope}
/// import dream_errors.{type Error}
///
/// pub fn proxy_request(
///   scope: Scope,
///   hosts: List(String),
///   transport: Transport(request, route, output),
///   request: request,
/// ) -> Result(Reply(request, output), Error(AgentError)) {
///   let proxy = create_proxy(scope, domains: hosts, transport:)
///   run_request(proxy, request)
/// }
/// ```
pub fn run_request(
  proxy: Proxy(request, route, output),
  request: request,
) -> Result(Reply(request, output), Error(AgentError)) {
  use target <- try(build_request(proxy, request))
  use reply <- try(run_adapter(proxy.scope, proxy.transport.dispatch, target))
  validate_reply(proxy, reply)
}

fn build_request(proxy: Proxy(request, route, output), request) {
  use target <- try(run_adapter(proxy.scope, proxy.transport.prepare, request))
  case is_permitted(target.host, proxy.domains) {
    True -> Ok(target)
    False ->
      Error(create_problem(
        proxy.scope,
        OperationDenied("Destination not allowed"),
      ))
  }
}

fn is_permitted(host, domains) -> Bool {
  host != "" && contains(domains, host)
}

fn validate_reply(proxy, reply) {
  case reply {
    Response(_) -> Ok(reply)
    Redirect(next) -> {
      use _ <- try(build_request(proxy, next))
      Ok(reply)
    }
  }
}

fn run_adapter(scope, adapter, input) {
  use answer <- try(
    run_guarded(adapter, scope, input)
    |> map_error(BackendCrashed)
    |> map_error(create_problem(scope, _)),
  )
  map_error(answer, create_problem(scope, _))
}

fn create_problem(scope: Scope, problem) {
  agent_error_to_dream_error(AgentError(
    Some(scope.run),
    None,
    SandboxFailed(problem),
  ))
}
