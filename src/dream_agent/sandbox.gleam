//// Run-scoped ownership for injected isolation backends. The backend is
//// trusted infrastructure. A Gleam callback alone provides no isolation.
//// Only dispatch an admitted operation under the current managed claim.

import dream_access.{type Actor}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{type SandboxFailure, SandboxMismatch}
import dream_agent/identity.{type RunId}
import dream_agent/internal/agent/authority.{get_organization}
import dream_agent/outcome.{SandboxFailed}
import dream_errors.{type Error}
import gleam/erlang/process.{type Monitor}
import gleam/option.{None, Some}
import gleam/result.{map_error, try}

/// The identity established by the authorized run owner.
pub type Scope {
  /// Preserve this pair through operation dispatch and cleanup.
  Scope(organization: String, run: RunId)
}

/// A trusted backend definition. Use backend-specific settings and
/// resources. Never run the command outside the selected isolation boundary.
pub type Sandbox(settings, resource, operation, output) {
  /// Open and close in the session process. Verify current authority and
  /// perform each admitted operation in its own worker. All workers stop
  /// before cleanup. The backend owns teardown of external resources.
  Sandbox(
    settings: settings,
    open: fn(settings, Scope) -> Result(resource, SandboxFailure),
    authorize: fn(Scope, Actor, operation) -> Result(Nil, SandboxFailure),
    execute: fn(resource, Actor, operation) -> Result(output, SandboxFailure),
    close: fn(resource) -> Result(Nil, SandboxFailure),
  )
}

/// The trusted driver supplies the run and current actor. The operation
/// type carries the backend's exact parameters and any required evidence.
pub type Request(operation) {
  /// Keep identity separate from untrusted arguments.
  Request(run: RunId, actor: Actor, operation: operation)
}

/// A live binding. The underlying resource never crosses this API.
pub opaque type Session(operation, output) {
  /// Typed for the backend's operation and result.
  Session(scope: Scope, handle: Handle(operation, output))
}

type Handle(operation, output)

/// Open the selected isolation backend for a verified run scope. Call from the process that owns that run. The backend must clean up partial acquisition on failure.
///
/// ### Use the backend selected for a run <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/sandbox_session.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/sandbox.{
///   type Request, type Sandbox, type Scope, type Session, run_operation,
///   start_session, stop_session,
/// }
/// import dream_errors.{type Error}
///
/// pub fn open_workspace(
///   sandbox: Sandbox(settings, resource, operation, output),
///   scope: Scope,
/// ) -> Result(Session(operation, output), Error(AgentError)) {
///   start_session(sandbox, scope:)
/// }
///
/// pub fn perform_work(
///   session: Session(operation, output),
///   request: Request(operation),
/// ) -> Result(output, Error(AgentError)) {
///   run_operation(session, request)
/// }
///
/// pub fn close_workspace(
///   session: Session(operation, output),
/// ) -> Result(Nil, Error(AgentError)) {
///   stop_session(session)
/// }
/// ```
pub fn start_session(
  sandbox: Sandbox(settings, resource, operation, output),
  scope scope: Scope,
) -> Result(Session(operation, output), Error(AgentError)) {
  use handle <- try(
    start_backend(
      sandbox.settings,
      scope,
      sandbox.open,
      sandbox.authorize,
      sandbox.execute,
      sandbox.close,
      run_checked,
    )
    |> map_error(build_error(_, scope.run)),
  )
  Ok(Session(scope, handle))
}

/// Submit one operation after scheduler admission. Recheck the current permissions against the exact actor and request before execution. An interrupted write can have an unknown outcome.
///
/// ### Use the backend selected for a run <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/sandbox_session.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/sandbox.{
///   type Request, type Sandbox, type Scope, type Session, run_operation,
///   start_session, stop_session,
/// }
/// import dream_errors.{type Error}
///
/// pub fn open_workspace(
///   sandbox: Sandbox(settings, resource, operation, output),
///   scope: Scope,
/// ) -> Result(Session(operation, output), Error(AgentError)) {
///   start_session(sandbox, scope:)
/// }
///
/// pub fn perform_work(
///   session: Session(operation, output),
///   request: Request(operation),
/// ) -> Result(output, Error(AgentError)) {
///   run_operation(session, request)
/// }
///
/// pub fn close_workspace(
///   session: Session(operation, output),
/// ) -> Result(Nil, Error(AgentError)) {
///   stop_session(session)
/// }
/// ```
pub fn run_operation(
  session: Session(operation, output),
  request: Request(operation),
) -> Result(output, Error(AgentError)) {
  case session.scope == Scope(get_organization(request.actor), request.run) {
    False -> Error(build_error(SandboxMismatch, session.scope.run))
    True ->
      run_backend(session.handle, request)
      |> map_error(build_error(_, session.scope.run))
  }
}

/// Stop the session, interrupt outstanding workers and wait for backend cleanup. Handle a cleanup failure as an unresolved external resource.
///
/// ### Use the backend selected for a run <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/sandbox_session.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/sandbox.{
///   type Request, type Sandbox, type Scope, type Session, run_operation,
///   start_session, stop_session,
/// }
/// import dream_errors.{type Error}
///
/// pub fn open_workspace(
///   sandbox: Sandbox(settings, resource, operation, output),
///   scope: Scope,
/// ) -> Result(Session(operation, output), Error(AgentError)) {
///   start_session(sandbox, scope:)
/// }
///
/// pub fn perform_work(
///   session: Session(operation, output),
///   request: Request(operation),
/// ) -> Result(output, Error(AgentError)) {
///   run_operation(session, request)
/// }
///
/// pub fn close_workspace(
///   session: Session(operation, output),
/// ) -> Result(Nil, Error(AgentError)) {
///   stop_session(session)
/// }
/// ```
pub fn stop_session(
  session: Session(operation, output),
) -> Result(Nil, Error(AgentError)) {
  stop_backend(session.handle) |> map_error(build_error(_, session.scope.run))
}

@internal
pub fn create_monitor(session: Session(operation, output)) -> Monitor {
  monitor_backend(session.handle)
}

@external(erlang, "dream_agent_sandbox_ffi", "monitor_backend")
fn monitor_backend(handle: Handle(operation, output)) -> Monitor

fn run_checked(
  scope: Scope,
  resource: resource,
  request: Request(operation),
  authorize: fn(Scope, Actor, operation) -> Result(Nil, SandboxFailure),
  execute: fn(resource, Actor, operation) -> Result(output, SandboxFailure),
) -> Result(output, SandboxFailure) {
  use Nil <- try(authorize(scope, request.actor, request.operation))
  execute(resource, request.actor, request.operation)
}

fn build_error(failure: SandboxFailure, run: RunId) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(Some(run), None, SandboxFailed(failure)))
}

@external(erlang, "dream_agent_sandbox_ffi", "start_backend")
fn start_backend(
  settings: settings,
  scope: Scope,
  open: fn(settings, Scope) -> Result(resource, SandboxFailure),
  authorize: fn(Scope, Actor, operation) -> Result(Nil, SandboxFailure),
  execute: fn(resource, Actor, operation) -> Result(output, SandboxFailure),
  close: fn(resource) -> Result(Nil, SandboxFailure),
  check: fn(
    Scope,
    resource,
    Request(operation),
    fn(Scope, Actor, operation) -> Result(Nil, SandboxFailure),
    fn(resource, Actor, operation) -> Result(output, SandboxFailure),
  ) -> Result(output, SandboxFailure),
) -> Result(Handle(operation, output), SandboxFailure)

@external(erlang, "dream_agent_sandbox_ffi", "run_backend")
fn run_backend(
  handle: Handle(operation, output),
  request: Request(operation),
) -> Result(output, SandboxFailure)

@external(erlang, "dream_agent_sandbox_ffi", "stop_backend")
fn stop_backend(
  handle: Handle(operation, output),
) -> Result(Nil, SandboxFailure)
