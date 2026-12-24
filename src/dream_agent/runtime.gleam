//// Start and locate isolated, supervised runtimes on this node. Neither
//// standalone agent steps nor user-defined control loops need these policies.

import dream_agent/config.{type Config, type Registry, validate_config}
import dream_agent/error.{type AgentError, format_error}
import dream_agent/failure.{
  type IsolationFault, InvalidRegistryShutdown, InvalidRestartCount,
  InvalidRestartPeriod,
}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/migration.{validate_schema}
import dream_agent/outcome.{
  ConfigInvalid, IsolationFailed, RuntimeNotFound, RuntimeStartFailed,
  RuntimeStopFailed,
}
import dream_errors.{type Error, get_cause}
import gleam/dynamic.{type Dynamic}
import gleam/erlang/process.{
  type Down, type Monitor, type Name, type Pid, type Subject, Abnormal,
  demonitor_process, monitor, new_name, new_selector, new_subject, select,
  select_specific_monitor, selector_receive_forever, self, send, trap_exits,
}
import gleam/erlang/reference.{type Reference}
import gleam/otp/actor.{
  type StartError, type Started, InitExited, InitFailed, Started,
}
import gleam/otp/static_supervisor.{
  type Supervisor, RestForOne, add, new, restart_tolerance, start,
}
import gleam/otp/supervision.{
  type ChildSpecification, type Restart, ChildSpecification, Permanent,
  Supervisor, Worker,
}
import gleam/result.{map_error, try}

/// Restart intensity for the runtime supervisor. This never retries a call.
pub type RestartPolicy {
  /// OTP counts restarts within the given period in seconds.
  RestartPolicy(restarts: Int, period_seconds: Int)
}

/// Time for the registry worker to exit on shutdown.
pub type RegistryShutdown {
  /// Independent of the deadline for draining a run.
  RegistryShutdown(milliseconds: Int)
}

/// The trusted adapter runs the database probe with the effective role
/// used by protected queries. A database error remains a typed error.
pub type Isolation {
  /// The first tenant saw the test row and the second could not.
  Isolated
  /// The database could not demonstrate the required separation.
  Unsafe(fault: IsolationFault)
}

/// The harness supplies its services, storage checks and supervisor policies.
/// The reader must check the installed schema without applying migrations.
pub type RuntimeConfig(services) {
  /// Keep the services and the agent tools on the same application type.
  RuntimeConfig(
    agents: Config(services),
    services: services,
    load_schema_version: fn(services) -> Result(Int, Error(AgentError)),
    run_isolation_probe: fn(services) -> Result(Isolation, Error(AgentError)),
    restart: RestartPolicy,
    registry_shutdown: RegistryShutdown,
  )
}

/// A boot-time name bound to one immutable definition. Reuse it on restarts.
/// Keep it private to the application, like the services it holds.
pub opaque type RuntimeName(services) {
  RuntimeName(
    scope: Name(Nil),
    group: Reference,
    registry: Registry(services),
    config: RuntimeConfig(services),
  )
}

/// A handle to one specific supervisor and its registration snapshot.
pub opaque type Runtime(services) {
  Runtime(root: Pid, registry: Registry(services))
}

type Startup(services) =
  Result(Runtime(services), Error(AgentError))

/// Preflight the supervisor settings and agent registrations before reading
/// the schema and exercising tenant isolation. Recheck on each runtime
/// start. No processes start here.
///
/// ### Validate managed startup before starting processes <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/runtime_preflight.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{type Config, type Registry}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/runtime.{
///   type Isolation, type RegistryShutdown, type RestartPolicy, RuntimeConfig,
///   validate_runtime,
/// }
/// import dream_errors.{type Error}
///
/// pub fn runtime_preflight(
///   agents: Config(services),
///   services: services,
///   load_schema_version: fn(services) -> Result(Int, Error(AgentError)),
///   run_isolation_probe: fn(services) -> Result(Isolation, Error(AgentError)),
///   restart: RestartPolicy,
///   registry_shutdown: RegistryShutdown,
/// ) -> Result(Registry(services), Error(AgentError)) {
///   RuntimeConfig(
///     agents:,
///     services:,
///     load_schema_version:,
///     run_isolation_probe:,
///     restart:,
///     registry_shutdown:,
///   )
///   |> validate_runtime
/// }
/// ```
pub fn validate_runtime(
  config: RuntimeConfig(services),
) -> Result(Registry(services), Error(AgentError)) {
  use registry <- try(validate_settings(config))
  use _ <- try(validate_installation(config))
  Ok(registry)
}

/// Validate registration and supervision settings without database access.
/// Allocate once per configured runtime at boot. Each name uses a permanent
/// BEAM atom, so never construct one per request, agent turn or restart.
///
/// ### Name a runtime at boot <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/named_definition.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/runtime.{
///   type RuntimeConfig, type RuntimeName, create_runtime_name,
/// }
/// import dream_errors.{type Error}
///
/// pub fn named_definition(
///   config: RuntimeConfig(services),
/// ) -> Result(RuntimeName(services), Error(AgentError)) {
///   create_runtime_name(config)
/// }
/// ```
pub fn create_runtime_name(
  config: RuntimeConfig(services),
) -> Result(RuntimeName(services), Error(AgentError)) {
  use registry <- try(validate_settings(config))
  Ok(RuntimeName(new_name("dream_agent"), reference.new(), registry, config))
}

/// Start a runtime owned by the calling process. The runtime stops when the
/// owner exits. A dedicated parent isolates OTP startup exits from the caller.
/// The schema reader runs in that parent and must be usable there.
///
/// ### Start a runtime for the calling process <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/local_runtime.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/runtime.{type Runtime, type RuntimeName, start_runtime}
/// import dream_errors.{type Error}
///
/// pub fn local_runtime(
///   name: RuntimeName(services),
/// ) -> Result(Runtime(services), Error(AgentError)) {
///   start_runtime(name)
/// }
/// ```
pub fn start_runtime(
  name: RuntimeName(services),
) -> Result(Runtime(services), Error(AgentError)) {
  let owner = self()
  let reply = new_subject()
  // The direct caller need not trap exits or run a supervisor.
  let #(_parent, watcher) =
    start_monitored(fn() { start_parent(owner, name, reply) })
  let selector =
    new_selector()
    |> select(reply)
    |> select_specific_monitor(watcher, handle_failure)
  let answer = selector_receive_forever(selector)
  demonitor_process(watcher)
  answer
}

/// Embed the tree under a host supervisor. The host chooses when to restart
/// the root. Each invocation checks the installed schema before starting OTP.
///
/// ### Attach the runtime to an application tree <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/hosted_runtime.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/runtime.{type RuntimeName, build_runtime_child}
/// import gleam/otp/static_supervisor.{type Supervisor}
/// import gleam/otp/supervision.{type ChildSpecification, type Restart}
///
/// pub fn hosted_runtime(
///   name: RuntimeName(services),
///   restart: Restart,
/// ) -> ChildSpecification(Supervisor) {
///   build_runtime_child(name, restart:)
/// }
/// ```
pub fn build_runtime_child(
  name: RuntimeName(services),
  restart restart: Restart,
) -> ChildSpecification(Supervisor) {
  // The host supervisor stores this factory across restarts.
  ChildSpecification(
    start: fn() { start_hosted(name) },
    restart: restart,
    significant: False,
    child_type: Supervisor,
  )
}

/// Resolve the current supervisor on this node, including after a restart.
/// A name can be absent during startup, shutdown or recovery.
///
/// ### Locate the current runtime <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/locate_runtime.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/runtime.{type Runtime, type RuntimeName, find_runtime}
/// import dream_errors.{type Error}
///
/// pub fn locate_runtime(
///   name: RuntimeName(services),
/// ) -> Result(Runtime(services), Error(AgentError)) {
///   find_runtime(name)
/// }
/// ```
pub fn find_runtime(
  name: RuntimeName(services),
) -> Result(Runtime(services), Error(AgentError)) {
  case get_local_members(name.scope, name.group) {
    [root] -> Ok(Runtime(root, name.registry))
    _ -> Error(create_error(RuntimeNotFound))
  }
}

/// Read the immutable registrations captured at startup. A snapshot does not
/// attest liveness, ownership of a run or authorization to dispatch an action.
///
/// ### Read the registrations for a turn <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/runtime_snapshot.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{type Registry}
/// import dream_agent/runtime.{type Runtime, get_registry}
///
/// pub fn runtime_snapshot(runtime: Runtime(services)) -> Registry(services) {
///   get_registry(runtime)
/// }
/// ```
pub fn get_registry(runtime: Runtime(services)) -> Registry(services) {
  runtime.registry
}

/// Stop the selected supervisor synchronously. A stale handle never stops a
/// replacement. A host can restart the root according to its child policy.
///
/// ### Stop a selected runtime <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/stop_selected.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/runtime.{type Runtime, stop_runtime}
/// import dream_errors.{type Error}
///
/// pub fn stop_selected(
///   runtime: Runtime(services),
/// ) -> Result(Nil, Error(AgentError)) {
///   stop_runtime(runtime)
/// }
/// ```
pub fn stop_runtime(
  runtime: Runtime(services),
) -> Result(Nil, Error(AgentError)) {
  stop_root(runtime.root) |> map_error(handle_stop_failure)
}

fn validate_settings(
  config: RuntimeConfig(services),
) -> Result(Registry(services), Error(AgentError)) {
  use _ <- try(validate_restart(config.restart))
  use _ <- try(validate_shutdown(config.registry_shutdown))
  validate_config(config.agents)
}

fn validate_installation(
  config: RuntimeConfig(services),
) -> Result(Nil, Error(AgentError)) {
  use installed <- try(config.load_schema_version(config.services))
  use Nil <- try(validate_schema(installed))
  use isolation <- try(config.run_isolation_probe(config.services))
  case isolation {
    Isolated -> Ok(Nil)
    Unsafe(fault) -> Error(create_error(IsolationFailed(fault)))
  }
}

fn validate_restart(policy: RestartPolicy) -> Result(Nil, Error(AgentError)) {
  case policy {
    RestartPolicy(count, _) if count < 0 ->
      Error(create_error(ConfigInvalid(InvalidRestartCount(count))))
    RestartPolicy(_, period) if period <= 0 ->
      Error(create_error(ConfigInvalid(InvalidRestartPeriod(period))))
    _ -> Ok(Nil)
  }
}

fn validate_shutdown(
  shutdown: RegistryShutdown,
) -> Result(Nil, Error(AgentError)) {
  case shutdown.milliseconds < 0 {
    True ->
      Error(
        create_error(
          ConfigInvalid(InvalidRegistryShutdown(shutdown.milliseconds)),
        ),
      )
    False -> Ok(Nil)
  }
}

fn start_parent(
  owner: Pid,
  name: RuntimeName(services),
  reply: Subject(Startup(services)),
) -> Nil {
  trap_exits(True)
  let owner_watch = monitor(owner)
  let answer = start_owned(name)
  send(reply, answer)
  case answer {
    Error(_reported) -> Nil
    // A schema reader can open its own short-lived links. Only the owner
    // or this supervisor ending should release the standalone parent.
    Ok(runtime) ->
      new_selector()
      |> select_specific_monitor(owner_watch, handle_exit)
      |> select_specific_monitor(monitor(runtime.root), handle_exit)
      |> selector_receive_forever
  }
}

fn start_owned(name: RuntimeName(services)) -> Startup(services) {
  use _ <- try(validate_installation(name.config))
  use root <- try(start_tree(name) |> map_error(handle_start_failure))
  Ok(Runtime(root.pid, name.registry))
}

fn start_hosted(
  name: RuntimeName(services),
) -> Result(Started(Supervisor), StartError) {
  use _ <- try(
    validate_installation(name.config) |> map_error(handle_preflight_failure),
  )
  start_tree(name)
}

fn start_tree(
  name: RuntimeName(services),
) -> Result(Started(Supervisor), StartError) {
  let policy = name.config.restart
  let scope = name.scope
  let group = name.group
  // OTP retains only the scope and group for restarting the registry.
  let registry =
    ChildSpecification(
      start: fn() { start_registry(scope, group) },
      restart: Permanent,
      significant: False,
      child_type: Worker(name.config.registry_shutdown.milliseconds),
    )
  new(strategy: RestForOne)
  |> restart_tolerance(
    intensity: policy.restarts,
    period: policy.period_seconds,
  )
  |> add(registry)
  |> start
}

fn start_registry(
  scope: Name(Nil),
  group: Reference,
) -> Result(Started(Nil), StartError) {
  case start_scope(scope, group) {
    Ok(pid) -> Ok(Started(pid, Nil))
    Error(reason) -> Error(InitExited(Abnormal(reason)))
  }
}

fn handle_failure(down: Down) -> Startup(services) {
  Error(handle_start_failure(InitExited(down.reason)))
}

fn handle_exit(_down: Down) -> Nil {
  Nil
}

fn handle_start_failure(reason: StartError) -> Error(AgentError) {
  create_error(RuntimeStartFailed(reason))
}

fn handle_preflight_failure(problem: Error(AgentError)) -> StartError {
  // OTP's child boundary takes text. Rebuild it from the typed cause so a
  // reader's arbitrary message cannot expose its connection details.
  InitFailed(format_error(get_cause(problem)))
}

fn handle_stop_failure(reason: Dynamic) -> Error(AgentError) {
  create_error(RuntimeStopFailed(reason))
}

@external(erlang, "erlang", "spawn_monitor")
fn start_monitored(parent: fn() -> Nil) -> #(Pid, Monitor)

@external(erlang, "dream_agent_scope_ffi", "start_scope")
fn start_scope(scope: Name(Nil), group: Reference) -> Result(Pid, Dynamic)

@external(erlang, "pg", "get_local_members")
fn get_local_members(scope: Name(Nil), group: Reference) -> List(Pid)

@external(erlang, "dream_agent_scope_ffi", "stop_root")
fn stop_root(root: Pid) -> Result(Nil, Dynamic)
