//// Run-scoped ownership for injected isolation backends. The backend is
//// trusted infrastructure. A Gleam callback alone provides no isolation.
//// Only dispatch an admitted operation under the current managed claim.

import dream_access.{type Actor}
import dream_agent/action.{type AttemptId}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  type SandboxFailure, BackendCrashed, RemoteAttemptChanged, RemoteJobChanged,
  RemoteRestrictionsChanged, RemoteScopeChanged, RemoteSetupFailed,
  SandboxMismatch,
}
import dream_agent/identity.{type RemoteJobId, type RunId}
import dream_agent/internal/agent/authority.{get_organization}
import dream_agent/internal/agent/callback.{run_guarded}
import dream_agent/outcome.{SandboxFailed}
import dream_agent/schema.{type Schema, build_schema, field, string_schema}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolFailure, type ToolOutput, ToolFailure,
  set_read_only, text_output, tool,
}
import dream_errors.{type Error, get_message}
import gleam/erlang/process.{type Monitor}
import gleam/option.{None, Some}
import gleam/result.{map_error, try}

/// A request to the selected backend. Treat every string as untrusted input.
/// Resolve files inside the granted workspace at the point of access.
pub type WorkspaceOperation {
  /// Execute inside the selected sandbox.
  Shell(command: String)
  /// Read a permitted text file.
  ReadFile(path: String)
  /// Write text to a permitted destination.
  WriteFile(path: String, content: String)
  /// Replace matching text under the backend's edit policy.
  EditFile(path: String, before: String, after: String)
  /// Find matching names beneath the supplied path.
  FindFiles(path: String, pattern: String)
  /// Search permitted file contents beneath the supplied path.
  SearchFiles(path: String, query: String)
}

/// Trusted invocation identity travels separately from model arguments.
pub type WorkspaceRequest {
  /// Preserve the original action, revision, precondition and attempt.
  WorkspaceRequest(call: ToolCall, operation: WorkspaceOperation)
}

/// Resolve the live session for an authorized call. The backend checks
/// permissions again and returns only text cleared for model consumption.
pub type WorkspaceAccess(services) =
  fn(ToolCall, services) ->
    Result(Session(WorkspaceRequest, String), ToolFailure)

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

/// Control-plane credentials. Pass these only to the trusted adapter.
/// Do not serialize the key into a job, operation or diagnostic.
pub type RemoteEndpoint {
  /// Authenticate the selected remote service independently of job data.
  RemoteEndpoint(url: String, api_key: String)
}

/// An immutable remote workspace contract. Use comparable policy data.
pub type RemoteJob(policy) {
  /// The service must attest the effective settings, including all restrictions.
  RemoteJob(id: RemoteJobId, scope: Scope, restrictions: policy)
}

/// A dispatch attributed to one job, actor and attempt.
pub type RemoteDispatch(policy, operation) {
  /// Keep any stable business identity and revision inside the operation.
  RemoteDispatch(
    job: RemoteJob(policy),
    attempt: AttemptId,
    actor: Actor,
    operation: operation,
  )
}

/// A service response with its original attribution.
pub type RemoteReply(policy, output) {
  /// Populate these fields from authenticated service evidence.
  RemoteReply(job: RemoteJob(policy), attempt: AttemptId, output: output)
}

/// Access requested for the container root or a single mount.
pub type MountAccess {
  /// The guest may read files.
  ReadOnly
  /// The guest may change files in the authorized workspace.
  Writable
}

/// A trusted binding. Resolve and pin each source before launching the job.
pub type Mount {
  /// Use structured mount arguments, never interpolate a shell command.
  Mount(source: String, destination: String, access: MountAccess)
}

/// Effective runtime identified by the trusted engine after creation.
pub type Isolation {
  /// The engine verified the gVisor sandbox for this job.
  GVisor
  /// Preserve a different runtime for comparison without executing the job.
  OtherRuntime(name: String)
}

/// Exact requested and observed isolation facts. Use comparable controls for
/// the authorized network, credentials and execution policy of the job.
pub type ContainerProfile(controls) {
  /// Inspect the effective mounts, image and runtime before any user code.
  ContainerProfile(
    isolation: Isolation,
    image: String,
    root: MountAccess,
    mounts: List(Mount),
    controls: controls,
  )
}

/// Platform identified by the trusted engine on the execution host.
pub type HostSystem {
  /// The host supports the Linux port.
  Linux
  /// The host supports the macOS port.
  MacOS
}

/// Isolation mechanism the port must enforce before admitting any command.
pub type HostIsolation {
  /// Linux namespace and mount isolation.
  Bubblewrap
  /// macOS sandbox profile.
  Seatbelt
}

/// The trusted port resolves paths inside the authorized workspace and
/// verifies effective isolation and controls on each acknowledgement.
pub type HostProfile(controls) {
  /// Use the same mount identity for execution, cancellation and cleanup.
  HostProfile(
    isolation: HostIsolation,
    workspace: String,
    root: MountAccess,
    writable: List(String),
    controls: controls,
  )
}

/// The engine and the requested workspace before host capability discovery.
pub opaque type HostSettings(port, controls, operation, output) {
  /// Keep host handles and the capability check outside the recorded job.
  HostSettings(
    engine: JobTransport(port, HostProfile(controls), operation, output),
    port: port,
    identify: fn(port) -> Result(HostSystem, SandboxFailure),
    workspace: String,
    writable: List(String),
    controls: controls,
  )
}

/// Service adapter with a bound URL and credential type.
pub type RemoteTransport(policy, operation, output) =
  JobTransport(RemoteEndpoint, policy, operation, output)

/// Service settings with connection credentials kept private.
pub type RemoteSettings(policy, operation, output) =
  JobSettings(RemoteEndpoint, policy, operation, output)

/// A verified workspace on an authenticated service.
pub type RemoteWorkspace(policy, operation, output) =
  JobWorkspace(RemoteEndpoint, policy, operation, output)

/// Protocol-specific operations supplied by an authenticated service adapter.
/// Reserve a distinct job for each workspace and a fresh attempt per dispatch.
/// The adapter owns cleanup of partially acquired resources on open errors.
pub type JobTransport(endpoint, policy, operation, output) {
  /// Release must check the exact scoped job at the destination. Preserve
  /// any uncertain effects for reconciliation outside the session.
  RemoteTransport(
    reserve: fn(Scope) -> RemoteJobId,
    open: fn(endpoint, RemoteJob(policy)) ->
      Result(RemoteJob(policy), SandboxFailure),
    authorize: fn(Scope, Actor, operation) -> Result(Nil, SandboxFailure),
    attempt: fn(operation) -> AttemptId,
    execute: fn(endpoint, RemoteDispatch(policy, operation)) ->
      Result(RemoteReply(policy, output), SandboxFailure),
    close: fn(endpoint, RemoteJob(policy)) ->
      Result(RemoteJob(policy), SandboxFailure),
  )
}

/// Private service configuration for the shared sandbox lifecycle.
pub opaque type JobSettings(endpoint, policy, operation, output) {
  /// Keep connection credentials out of the workspace policy.
  JobSettings(
    endpoint: endpoint,
    restrictions: policy,
    transport: JobTransport(endpoint, policy, operation, output),
  )
}

/// A verified remote job and its original control connection.
pub opaque type JobWorkspace(endpoint, policy, operation, output) {
  /// Only the acknowledged job may receive later operations.
  JobWorkspace(
    settings: JobSettings(endpoint, policy, operation, output),
    job: RemoteJob(policy),
  )
}

type Handle(operation, output)

/// Connect a remote service through the sandbox lifecycle. Its authenticated
/// transport must enforce the exact scope and restrictions at the destination.
///
/// ### Attach a remote workspace to a run <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/remote_session.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/sandbox.{
///   type RemoteTransport, type Scope, remote_sandbox, start_session,
/// }
///
/// pub fn connect_workspace(
///   transport: RemoteTransport(policy, operation, output),
///   restrictions: policy,
///   scope: Scope,
///   url: String,
///   api_key: String,
/// ) {
///   remote_sandbox(
///     transport,
///     restrictions: restrictions,
///     url: url,
///     api_key: api_key,
///   )
///   |> start_session(scope: scope)
/// }
/// ```
pub fn remote_sandbox(
  transport: RemoteTransport(policy, operation, output),
  restrictions restrictions: policy,
  url url: String,
  api_key api_key: String,
) -> Sandbox(
  RemoteSettings(policy, operation, output),
  RemoteWorkspace(policy, operation, output),
  operation,
  output,
) {
  build_sandbox(transport, RemoteEndpoint(url, api_key), restrictions)
}

/// Select gVisor with a read-only root and the explicit workspace mounts.
/// The engine must inspect the effective profile before returning from open.
/// Fail closed on unavailable isolation. Close must stop all descendants,
/// remove the reserved container and release mounts even after interrupted work.
///
/// ### Bind a gVisor engine to a run <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/container_session.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/sandbox.{
///   type ContainerProfile, type JobTransport, type Mount, type Scope,
///   container_sandbox, start_session,
/// }
///
/// pub fn start_container(
///   engine: JobTransport(port, ContainerProfile(controls), operation, output),
///   port: port,
///   image: String,
///   mounts: List(Mount),
///   controls: controls,
///   scope: Scope,
/// ) {
///   container_sandbox(
///     engine,
///     port,
///     image: image,
///     mounts: mounts,
///     controls: controls,
///   )
///   |> start_session(scope: scope)
/// }
/// ```
pub fn container_sandbox(
  engine: JobTransport(port, ContainerProfile(controls), operation, output),
  port: port,
  image image: String,
  mounts mounts: List(Mount),
  controls controls: controls,
) -> Sandbox(
  JobSettings(port, ContainerProfile(controls), operation, output),
  JobWorkspace(port, ContainerProfile(controls), operation, output),
  operation,
  output,
) {
  let profile = ContainerProfile(GVisor, image, ReadOnly, mounts, controls)
  build_sandbox(engine, port, profile)
}

/// Identify the execution host when opening the session. The trusted port
/// must report BackendUnavailable if it cannot provide the selected isolation.
/// Check every writable path against the mounted workspace and the current
/// grant. The controls include the required network and execution policy.
///
/// ### Select the isolation port on the execution host <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/host_session.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type SandboxFailure}
/// import dream_agent/sandbox.{
///   type HostProfile, type HostSystem, type JobTransport, type Scope, os_sandbox,
///   start_session,
/// }
///
/// pub fn start_host(
///   engine: JobTransport(port, HostProfile(controls), operation, output),
///   port: port,
///   identify: fn(port) -> Result(HostSystem, SandboxFailure),
///   workspace: String,
///   writable: List(String),
///   controls: controls,
///   scope: Scope,
/// ) {
///   os_sandbox(engine, port, identify:, workspace:, writable:, controls:)
///   |> start_session(scope: scope)
/// }
/// ```
pub fn os_sandbox(
  engine: JobTransport(port, HostProfile(controls), operation, output),
  port: port,
  identify identify: fn(port) -> Result(HostSystem, SandboxFailure),
  workspace workspace: String,
  writable writable: List(String),
  controls controls: controls,
) -> Sandbox(
  HostSettings(port, controls, operation, output),
  JobWorkspace(port, HostProfile(controls), operation, output),
  operation,
  output,
) {
  let settings =
    HostSettings(engine, port, identify, workspace, writable, controls)
  Sandbox(settings, start_host, engine.authorize, run_remote, stop_remote)
}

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

/// Build an effectful shell tool. Never fall back to a host shell.
///
/// ### Bind tools to a sandbox session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/workspace_tools.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/sandbox.{
///   type WorkspaceAccess, create_file_tools, create_shell_tool,
/// }
/// import dream_agent/tool.{type Tool}
///
/// pub fn workspace_tools(
///   access: WorkspaceAccess(services),
/// ) -> List(Tool(services)) {
///   [create_shell_tool(access), ..create_file_tools(access)]
/// }
/// ```
pub fn create_shell_tool(access: WorkspaceAccess(services)) -> Tool(services) {
  create_workspace_tool(
    access,
    "shell",
    "Run a command in the sandbox.",
    command_schema(),
  )
}

/// Build file tools for the same live session. Only read, find and search are reads.
///
/// ### Bind tools to a sandbox session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/workspace_tools.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/sandbox.{
///   type WorkspaceAccess, create_file_tools, create_shell_tool,
/// }
/// import dream_agent/tool.{type Tool}
///
/// pub fn workspace_tools(
///   access: WorkspaceAccess(services),
/// ) -> List(Tool(services)) {
///   [create_shell_tool(access), ..create_file_tools(access)]
/// }
/// ```
pub fn create_file_tools(
  access: WorkspaceAccess(services),
) -> List(Tool(services)) {
  let read =
    create_workspace_tool(
      access,
      "read_file",
      "Read a text file.",
      read_schema(),
    )
  let write =
    create_workspace_tool(
      access,
      "write_file",
      "Write a text file.",
      write_schema(),
    )
  let edit =
    create_workspace_tool(
      access,
      "edit_file",
      "Replace text in a file.",
      edit_schema(),
    )
  let find =
    create_workspace_tool(
      access,
      "find_files",
      "Find files by name.",
      find_schema(),
    )
  let search =
    create_workspace_tool(
      access,
      "search_files",
      "Search file contents.",
      search_schema(),
    )
  [set_read_only(read), write, edit, set_read_only(find), set_read_only(search)]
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

fn build_sandbox(
  transport: JobTransport(endpoint, policy, operation, output),
  endpoint: endpoint,
  restrictions: policy,
) -> Sandbox(
  JobSettings(endpoint, policy, operation, output),
  JobWorkspace(endpoint, policy, operation, output),
  operation,
  output,
) {
  let settings = JobSettings(endpoint, restrictions, transport)
  Sandbox(settings, start_remote, transport.authorize, run_remote, stop_remote)
}

fn start_host(
  settings: HostSettings(port, controls, operation, output),
  scope: Scope,
) -> Result(
  JobWorkspace(port, HostProfile(controls), operation, output),
  SandboxFailure,
) {
  use host <- try(settings.identify(settings.port))
  let isolation = case host {
    Linux -> Bubblewrap
    MacOS -> Seatbelt
  }
  let profile =
    HostProfile(
      isolation,
      settings.workspace,
      ReadOnly,
      settings.writable,
      settings.controls,
    )
  start_remote(JobSettings(settings.port, profile, settings.engine), scope)
}

fn start_remote(
  settings: JobSettings(endpoint, policy, operation, output),
  scope: Scope,
) -> Result(JobWorkspace(endpoint, policy, operation, output), SandboxFailure) {
  let id = settings.transport.reserve(scope)
  let job = RemoteJob(id, scope, settings.restrictions)
  use received <- try(settings.transport.open(settings.endpoint, job))
  let workspace = JobWorkspace(settings, job)
  case validate_job(job, received) {
    Ok(Nil) -> Ok(workspace)
    Error(reason) -> handle_rejection(workspace, reason)
  }
}

fn handle_rejection(
  workspace: JobWorkspace(endpoint, policy, operation, output),
  reason: SandboxFailure,
) -> Result(JobWorkspace(endpoint, policy, operation, output), SandboxFailure) {
  case stop_remote(workspace) {
    Ok(Nil) -> Error(reason)
    Error(cleanup) -> Error(RemoteSetupFailed(reason, cleanup))
  }
}

fn run_remote(
  workspace: JobWorkspace(endpoint, policy, operation, output),
  actor: Actor,
  operation: operation,
) -> Result(output, SandboxFailure) {
  let settings = workspace.settings
  let attempt = settings.transport.attempt(operation)
  let dispatch = RemoteDispatch(workspace.job, attempt, actor, operation)
  use reply <- try(settings.transport.execute(settings.endpoint, dispatch))
  use Nil <- try(validate_job(workspace.job, reply.job))
  case reply.attempt == attempt {
    True -> Ok(reply.output)
    False -> Error(RemoteAttemptChanged(attempt, reply.attempt))
  }
}

fn stop_remote(
  workspace: JobWorkspace(endpoint, policy, operation, output),
) -> Result(Nil, SandboxFailure) {
  let settings = workspace.settings
  use response <- try(
    run_guarded(settings.transport.close, settings.endpoint, workspace.job)
    |> map_error(BackendCrashed),
  )
  use released <- try(response)
  validate_job(workspace.job, released)
}

fn validate_job(
  expected: RemoteJob(policy),
  received: RemoteJob(policy),
) -> Result(Nil, SandboxFailure) {
  case
    expected.id == received.id,
    expected.scope == received.scope,
    expected.restrictions == received.restrictions
  {
    False, _, _ -> Error(RemoteJobChanged(expected.id, received.id))
    _, False, _ -> Error(RemoteScopeChanged(expected.id))
    _, _, False -> Error(RemoteRestrictionsChanged(expected.id))
    _, _, _ -> Ok(Nil)
  }
}

fn create_workspace_tool(
  access: WorkspaceAccess(services),
  name: String,
  description: String,
  schema: Schema(WorkspaceOperation),
) -> Tool(services) {
  tool(name:, description:, input: schema, run: fn(operation, call, services) {
    run_workspace(access, operation, call, services)
  })
}

fn run_workspace(
  access: WorkspaceAccess(services),
  operation: WorkspaceOperation,
  call: ToolCall,
  services: services,
) -> Result(ToolOutput, ToolFailure) {
  use session <- try(access(call, services))
  let request =
    Request(call.run_id, call.actor, WorkspaceRequest(call, operation))
  case run_operation(session, request) {
    Ok(output) -> Ok(text_output(output))
    Error(problem) -> Error(ToolFailure(get_message(problem)))
  }
}

fn command_schema() -> Schema(WorkspaceOperation) {
  use command <- field("command", string_schema(), "Command for the sandbox")
  build_schema(Shell(command))
}

fn read_schema() -> Schema(WorkspaceOperation) {
  use path <- field("path", string_schema(), "Workspace path")
  build_schema(ReadFile(path))
}

fn write_schema() -> Schema(WorkspaceOperation) {
  use path <- field("path", string_schema(), "Workspace path")
  use content <- field("content", string_schema(), "Text to write")
  build_schema(WriteFile(path, content))
}

fn edit_schema() -> Schema(WorkspaceOperation) {
  use path <- field("path", string_schema(), "Workspace path")
  use before <- field("before", string_schema(), "Text to replace")
  use after <- field("after", string_schema(), "Replacement text")
  build_schema(EditFile(path, before, after))
}

fn find_schema() -> Schema(WorkspaceOperation) {
  use path <- field("path", string_schema(), "Workspace path")
  use pattern <- field("pattern", string_schema(), "File name pattern")
  build_schema(FindFiles(path, pattern))
}

fn search_schema() -> Schema(WorkspaceOperation) {
  use path <- field("path", string_schema(), "Workspace path")
  use query <- field("query", string_schema(), "Text to find")
  build_schema(SearchFiles(path, query))
}
