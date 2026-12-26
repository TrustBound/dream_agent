//// Start and locate isolated, supervised runtimes on this node. Neither
//// standalone agent steps nor user-defined control loops need these policies.

import dream_access.{
  type Actor, type AgentRef, type AuditRecord, type GrantId, type Principal,
  Actor, StandingInFor,
}
import dream_agent/access.{type Operation, ChangeSchedule, Operate}
import dream_agent/agent.{type AgentBinding, get_agent_ref}
import dream_agent/authorization.{
  type ManagedAuthority, type ManagedResult, type StandInKey, Inactive,
  ManagedStore, StandInKey, run_authorized,
}
import dream_agent/config.{
  type Config, type Registry, get_schedules, get_secrets, validate_config,
}
import dream_agent/error.{type AgentError, format_error}
import dream_agent/execution.{type Run}
import dream_agent/failure.{
  type IsolationFault, DuplicateSchedule, InvalidRegistryShutdown,
  InvalidRestartCount, InvalidRestartPeriod, InvalidWarmDuration,
  UnknownSchedule,
}
import dream_agent/identity.{type RunId, type RunVersion}
import dream_agent/internal/access/editor.{validate_editor}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/migration.{validate_schema}
import dream_agent/outcome.{
  type Wait, ConfigInvalid, Finished, IsolationFailed, ProviderTurn, RunFinished,
  RuntimeNotFound, RuntimeStartFailed, RuntimeStopFailed, StandInChanged,
  StandInUnavailable, WaitingForTask,
}
import dream_agent/protection.{type Secrets, remove_secrets}
import dream_agent/provider.{type Model, Model}
import dream_agent/schedule.{
  type Cadence, type Schedule, type ScheduleClock, type SchedulePlan, type Tick,
  type Timing, create_schedule_keeper, get_timing_name, validate_schedule,
}
import dream_agent/subagent.{type TreeClaim}
import dream_agent/timer.{
  type TimerUpdate, DecisionTimer, handle_timer, restore_timers,
}
import dream_agent/trace.{type Trace, ModelCall, ToolExecution, run_span}
import dream_errors.{type Error, get_cause}
import dream_uuid.{type Uuid}
import gleam/dict.{type Dict, get, new as empty_dict, upsert}
import gleam/dynamic.{type Dynamic}
import gleam/erlang/process.{
  type Down, type Monitor, type Name, type Pid, type Subject, Abnormal,
  demonitor_process, is_alive, monitor, new_name, new_selector, new_subject,
  select, select_specific_monitor, selector_receive_forever, self, send,
  trap_exits,
}
import gleam/erlang/reference.{type Reference}
import gleam/int.{max}
import gleam/list.{fold, group, map, max as maximum}
import gleam/option.{type Option, None, Some, from_result}
import gleam/set.{type Set, contains, insert, new as empty_set}

import gleam/order.{Lt}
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
import gleam/result.{flatten, map_error, try}
import gleam/time/duration.{
  type Duration, compare, subtract, to_seconds_and_nanoseconds,
}
import gleam/time/timestamp.{
  type Timestamp, compare as compare_time, difference, system_time,
}

/// Restart intensity for the runtime supervisor. This never retries a call.
pub type RestartPolicy {
  /// Stop this supervisor when a child first needs a restart.
  StopOnFirstRestart(period_seconds: Int)
  /// Permit a positive number of restarts within the supplied period.
  AllowRestarts(restarts: Int, period_seconds: Int)
}

/// Time for the registry worker to exit on shutdown.
pub type RegistryShutdown {
  /// Send the shutdown signal without allowing a grace interval.
  NoShutdownGrace
  /// Give the registry a positive interval independent of the run drain deadline.
  ShutdownGrace(milliseconds: Int)
}

/// Policy for a worker after its waiting state is durable.
pub type IdlePolicy {
  /// Commit a clean park without starting a warm timer.
  ParkImmediately
  /// Retain the worker for a positive duration chosen by the harness.
  KeepWarmFor(duration: Duration)
}

/// A committed wait and its exact process registration under a tree claim.
pub type WaitingWorker {
  /// Use the version at the start of the wait, not the latest run version.
  WaitingWorker(
    organization: String,
    run: RunId,
    version: RunVersion,
    claim: TreeClaim,
    instance: Uuid,
  )
}

/// An instruction to the trusted driver. It grants no permission.
pub type IdleAction {
  /// The timer belongs to a different process, claim or wait.
  IgnoreTimer
  /// Keep the process registered and schedule the remaining interval.
  StayWarm(remaining: Duration)
  /// Flush the journal and commit the fenced park before exiting.
  ParkWorker(worker: WaitingWorker)
}

/// A trusted observation of the original wait under current authority.
pub type IdleState(session) {
  /// Keep only the refreshed, permitted session in memory.
  StillWaiting(current: WaitingWorker, committed: session)
  /// The driver revalidated ownership, permissions and durable input.
  Reactivated(committed: session)
  /// The process no longer owns this wait.
  WorkerReplaced
}

/// Bind to the managed agent and original committed wait. All callbacks
/// execute in the dedicated worker. The lease renewer is independent.
pub type IdleDriver(session) {
  /// Measure elapsed time since the original commit, including time asleep.
  /// Arm the wake before hibernating. Consume the signal and disarm any
  /// outstanding timer before refreshing. Commit a fenced park before exit.
  IdleDriver(
    agent: AgentRef,
    override: fn(AgentRef) -> Option(IdlePolicy),
    elapsed: fn() -> Duration,
    refresh: fn(WaitingWorker, session) ->
      Result(IdleState(session), Error(AgentError)),
    arm: fn(WaitingWorker, Duration) -> Nil,
    consume: fn() -> Nil,
    resume: fn(session) -> Nil,
    park: fn(WaitingWorker) -> Result(Nil, Error(AgentError)),
    failed: fn(Error(AgentError)) -> Nil,
  )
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
    idle: IdlePolicy,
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
    schedules: Dict(String, List(SchedulePlan(services))),
  )
}

/// The complete change sent to the authorization audit and protected write.
pub type ScheduleChange {
  /// Replace the cadence of the registered schedule for the editor's tenant.
  SaveTime(name: String, cadence: Cadence)
  /// Remove only the tenant override.
  DeleteTime(name: String)
}

/// Bind the registered plans and one transaction for the authenticated editor.
/// Lock the current membership, registration and organization rules through
/// commit. The store resolves the schedule reference from the registered name.
pub type ScheduleWriter(services, transaction) {
  /// Record every verdict. Apply only an allowed change in the same transaction.
  ScheduleWriter(
    runtime: RuntimeName(services),
    transaction: transaction,
    load_editor: fn(transaction, Principal) ->
      Result(ManagedAuthority, Error(AgentError)),
    record: fn(transaction, ScheduleChange, AuditRecord(Operation)) ->
      Result(Nil, Error(AgentError)),
    apply: fn(transaction, ScheduleChange, AuditRecord(Operation)) ->
      Result(Nil, Error(AgentError)),
  )
}

type ScheduleEdit(services, transaction) {
  ScheduleEdit(
    store: ScheduleWriter(services, transaction),
    change: ScheduleChange,
  )
}

/// Recovery of one registered schedule, including individual timer failures.
pub type ScheduleRecovery {
  /// A load failure leaves this schedule unresolved. Other plans have their own results.
  ScheduleRecovery(
    name: String,
    updates: Result(
      List(TimerUpdate(Tick, Error(AgentError))),
      Error(AgentError),
    ),
  )
}

/// A handle to one specific supervisor and its registration snapshot.
pub opaque type Runtime(services) {
  Runtime(
    root: Pid,
    registry: Registry(services),
    scope: Name(Nil),
    group: Reference,
    idle: IdlePolicy,
  )
}

/// One trusted description drives both the live registry and the span.
pub type TracedActivity {
  /// Only the provider and model identifiers are observed.
  TraceModel(model: Model)
  /// Keep the call reference local to the registry.
  TraceTool(name: String, call_id: String)
}

/// Current local worker activity, separate from the durable run status.
pub type Activity {
  /// Configured provider and model identifiers.
  CallingModel(provider: String, model: String)
  /// Operational identifiers only. Arguments and results stay private.
  RunningTool(name: String, call_id: String)
  /// A registered operation label.
  ApplyingFunction(name: String)
  /// A live worker waiting for an event.
  WaitingFor(Wait)
  /// The worker is present between operations.
  Idle
}

/// A point-in-time observation of a worker on the selected runtime's node.
pub type LiveRun {
  /// Work done counts BEAM reductions over the lifetime of this process.
  LiveRun(
    run_id: RunId,
    agent_path: String,
    node: String,
    doing: Activity,
    since: Timestamp,
    memory_bytes: Int,
    waiting_messages: Int,
    work_done: Int,
  )
}

/// Measurements for this runtime and organization. No free-form labels,
/// conversation content, run identifiers or worker identifiers are exported.
pub type LiveMetrics {
  /// Count each run once even if several operations share it.
  LiveMetrics(
    runs: Dict(AgentRef, Int),
    largest_memory_bytes: Option(Int),
    longest_mailbox: Option(Int),
    longest_provider_wait: Option(Duration),
  )
}

/// Resolve the authenticated operator and record the decision in this transaction.
pub type LiveAccess(transaction) {
  /// Load current membership and rules without taking roles from a caller.
  LiveAccess(
    transaction: transaction,
    load: fn(transaction, Principal) ->
      Result(ManagedAuthority, Error(AgentError)),
    record: fn(transaction, AuditRecord(Operation)) ->
      Result(Nil, Error(AgentError)),
  )
}

/// The harness controls the timer and observation transaction. The callback
/// reads the live registry under the operator’s current permissions.
pub type MetricTimer(transaction, handle, problem) {
  /// Register must clean up partial failures. Unregister must prevent new
  /// callbacks and drain active ones before reporting success.
  MetricTimer(
    register: fn(
      fn(LiveAccess(transaction), Timestamp) ->
        Result(ManagedResult(LiveMetrics), Error(AgentError)),
    ) -> Result(handle, problem),
    unregister: fn(handle) -> Result(Nil, problem),
  )
}

/// A registration paired with the timer that owns it.
pub opaque type MetricSource(handle, problem) {
  MetricSource(handle: handle, unregister: fn(handle) -> Result(Nil, problem))
}

/// Durable evidence that this server instance stopped admitting work.
pub type DrainReceipt {
  /// A replacement runtime always has its own owner ID.
  DrainReceipt(owner: Uuid, authority: DrainAuthority)
}

/// A reference to the recorded decision for this runtime instance.
pub type DrainAuthority {
  /// A reference alone never authorizes the operation.
  DrainAuthority(Uuid)
}

/// The host validates authority over the entire selected runtime.
/// An organization-scoped permission alone cannot drain a shared node.
pub type DrainStore(services, transaction) {
  /// In the same transaction as the audit, check the exact runtime
  /// mapping, gate new admissions and return the original receipt.
  DrainStore(
    access: LiveAccess(transaction),
    close_intake: fn(transaction, Runtime(services), AuditRecord(Operation)) ->
      Result(DrainReceipt, Error(AgentError)),
  )
}

type Observations {
  Observations(at: Timestamp, seen: Set(RunId), metrics: LiveMetrics)
}

type Worker {
  WorkerActivity(
    id: RunId,
    agent: AgentRef,
    path: String,
    doing: Activity,
    since: Timestamp,
  )
}

type View(services, transaction) {
  View(runtime: Runtime(services), access: LiveAccess(transaction))
}

type Snapshot =
  #(Worker, String, Int, Int, Int)

type Startup(services) =
  Result(Runtime(services), Error(AgentError))

/// The exact consent record. Role snapshots cannot be used as authority.
pub type StandInChange {
  /// The authenticated owner authorizes only this agent and expiry.
  IssueStandIn(key: StandInKey, expires_at: Timestamp)
  /// Keep the issued record when recording a withdrawal.
  WithdrawStandIn(key: StandInKey)
}

/// A trusted writer for one stable grant identity.
pub type StandInWriter(connection) {
  /// Authenticate the owner and check the live binding in the transaction.
  /// Return the actual committed change from storage, never a request echo.
  StandInWriter(
    connection: connection,
    grant: GrantId,
    save: fn(connection, Principal, StandInChange) ->
      Result(StandInChange, Error(AgentError)),
  )
}

/// A scoped consent snapshot. Recheck authority before every protected use.
pub type StandIn {
  /// Resolve the owner's current roles independently of the submitted identity.
  StandIn(
    key: StandInKey,
    owner: Principal,
    issued_at: Timestamp,
    expires_at: Timestamp,
    withdrawn_at: Option(Timestamp),
    checked_at: Timestamp,
  )
}

/// Resolve one original grant under authenticated access inside the store.
pub type StandInReader(connection) {
  /// Return None for absent or unauthorized records. Read the database clock
  /// after locking the record. Preserve failures separately from refusals.
  StandInReader(
    connection: connection,
    grant: GrantId,
    load: fn(connection, Principal, StandInKey) ->
      Result(Option(StandIn), Error(AgentError)),
  )
}

/// Read a live grant for the authenticated owner. Treat any mismatched,
/// unavailable, withdrawn or expired grant as the same typed refusal.
///
/// ### Check current delegated consent <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/live_stand_in.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/runtime.{type StandIn, type StandInReader, load_stand_in}
/// import dream_errors.{type Error}
///
/// pub fn check_consent(
///   binding: AgentBinding(services, input, output),
///   reader: StandInReader(connection),
///   owner: Principal,
/// ) -> Result(StandIn, Error(AgentError)) {
///   load_stand_in(binding, reader, by: owner)
/// }
/// ```
pub fn load_stand_in(
  binding: AgentBinding(services, input, output),
  reader: StandInReader(connection),
  by person: Principal,
) -> Result(StandIn, Error(AgentError)) {
  let key =
    StandInKey(
      person.organization,
      reader.grant,
      person.id,
      get_agent_ref(binding),
    )
  use record <- try(reader.load(reader.connection, person, key))
  case record {
    None -> Error(create_error(StandInUnavailable))
    Some(saved) -> require_consent(saved, key)
  }
}

/// Record consent for this managed agent. Use the result only as a lookup
/// key. Each protected action still requires live consent and permission.
///
/// ### Record owner consent and its withdrawal <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/stand_in_records.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/authorization.{type StandInKey}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/runtime.{
///   type StandInWriter, save_stand_in_grant, save_stand_in_withdrawal,
/// }
/// import dream_errors.{type Error}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn grant_consent(
///   binding: AgentBinding(services, input, output),
///   writer: StandInWriter(connection),
///   owner: Principal,
///   expiry: Timestamp,
/// ) -> Result(StandInKey, Error(AgentError)) {
///   save_stand_in_grant(binding, writer, by: owner, until: expiry)
/// }
///
/// pub fn withdraw_consent(
///   grant: StandInKey,
///   writer: StandInWriter(connection),
///   owner: Principal,
/// ) -> Result(Nil, Error(AgentError)) {
///   save_stand_in_withdrawal(grant, writer, by: owner)
/// }
/// ```
pub fn save_stand_in_grant(
  binding: AgentBinding(services, input, output),
  writer: StandInWriter(connection),
  by owner: Principal,
  until expiry: Timestamp,
) -> Result(StandInKey, Error(AgentError)) {
  let key =
    StandInKey(
      owner.organization,
      writer.grant,
      owner.id,
      get_agent_ref(binding),
    )
  use _ <- try(save_consent(writer, owner, IssueStandIn(key, expiry)))
  Ok(key)
}

/// Identify the owner for this run without modifying the agent definition.
/// Supply the authenticated principal. This check does not prove consent.
/// Call run_stand_in to lock the live grant before each protected operation.
///
/// ### Identify a delegate for one run <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/stand_in_actor.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Actor, type Principal}
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/authorization.{type StandInKey}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/runtime.{create_stand_in_actor}
/// import dream_errors.{type Error}
///
/// pub fn identify_delegate(
///   binding: AgentBinding(services, input, output),
///   owner: Principal,
///   key: StandInKey,
/// ) -> Result(Actor, Error(AgentError)) {
///   create_stand_in_actor(binding, owner, key)
/// }
/// ```
pub fn create_stand_in_actor(
  binding: AgentBinding(services, input, output),
  owner: Principal,
  key: StandInKey,
) -> Result(Actor, Error(AgentError)) {
  let agent = get_agent_ref(binding)
  case key == StandInKey(owner.organization, key.grant, owner.id, agent) {
    True -> Ok(Actor(StandingInFor(owner, key.grant), [agent]))
    False -> Error(create_error(StandInChanged))
  }
}

/// Withdraw only this owner's exact grant. Unrelated grants remain usable.
///
/// ### Record owner consent and its withdrawal <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/stand_in_records.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/authorization.{type StandInKey}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/runtime.{
///   type StandInWriter, save_stand_in_grant, save_stand_in_withdrawal,
/// }
/// import dream_errors.{type Error}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn grant_consent(
///   binding: AgentBinding(services, input, output),
///   writer: StandInWriter(connection),
///   owner: Principal,
///   expiry: Timestamp,
/// ) -> Result(StandInKey, Error(AgentError)) {
///   save_stand_in_grant(binding, writer, by: owner, until: expiry)
/// }
///
/// pub fn withdraw_consent(
///   grant: StandInKey,
///   writer: StandInWriter(connection),
///   owner: Principal,
/// ) -> Result(Nil, Error(AgentError)) {
///   save_stand_in_withdrawal(grant, writer, by: owner)
/// }
/// ```
pub fn save_stand_in_withdrawal(
  grant: StandInKey,
  writer: StandInWriter(connection),
  by owner: Principal,
) -> Result(Nil, Error(AgentError)) {
  let expected =
    StandInKey(owner.organization, writer.grant, owner.id, grant.agent)
  case grant == expected {
    False -> Error(create_error(StandInChanged))
    True -> save_consent(writer, owner, WithdrawStandIn(grant))
  }
}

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
///   type IdlePolicy, type Isolation, type RegistryShutdown, type RestartPolicy,
///   RuntimeConfig, validate_runtime,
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
///   idle: IdlePolicy,
/// ) -> Result(Registry(services), Error(AgentError)) {
///   RuntimeConfig(
///     agents:,
///     services:,
///     load_schema_version:,
///     run_isolation_probe:,
///     restart:,
///     registry_shutdown:,
///     idle:,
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
  let schedules = group(get_schedules(registry), by: get_schedule_name)
  Ok(RuntimeName(
    new_name("dream_agent"),
    reference.new(),
    registry,
    config,
    schedules,
  ))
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
    [root] ->
      Ok(Runtime(root, name.registry, name.scope, name.group, name.config.idle))
    _ -> Error(create_error(RuntimeNotFound))
  }
}

/// Save a validated cadence under ChangeSchedule. Only the registered name
/// and requested time enter the transaction. Derive the tenant from the editor.
///
/// ### Save or remove a tenant cadence <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/edit_schedule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/authorization.{type ManagedResult}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/runtime.{
///   type ScheduleWriter, delete_schedule_time, save_schedule,
/// }
/// import dream_agent/schedule.{type Schedule, type Timing}
/// import dream_errors.{type Error}
///
/// pub fn change_time(
///   plan: Schedule(services, message),
///   writer: ScheduleWriter(services, transaction),
///   admin: Principal,
/// ) -> Result(ManagedResult(Nil), Error(AgentError)) {
///   save_schedule(plan, writer, by: admin)
/// }
///
/// pub fn restore_time(
///   plan: Timing(services, message, state),
///   writer: ScheduleWriter(services, transaction),
///   admin: Principal,
/// ) -> Result(ManagedResult(Nil), Error(AgentError)) {
///   delete_schedule_time(plan, writer, by: admin)
/// }
/// ```
pub fn save_schedule(
  plan: Schedule(services, message),
  writer: ScheduleWriter(services, transaction),
  by person: Principal,
) -> Result(ManagedResult(Nil), Error(AgentError)) {
  use checked <- try(validate_schedule(plan))
  run_schedule_edit(SaveTime(checked.name, checked.cadence), writer, person)
}

/// Remove the authenticated editor's override under ChangeSchedule.
/// The original schedule and previously recorded occurrences stay intact.
///
/// ### Save or remove a tenant cadence <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/edit_schedule.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/authorization.{type ManagedResult}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/runtime.{
///   type ScheduleWriter, delete_schedule_time, save_schedule,
/// }
/// import dream_agent/schedule.{type Schedule, type Timing}
/// import dream_errors.{type Error}
///
/// pub fn change_time(
///   plan: Schedule(services, message),
///   writer: ScheduleWriter(services, transaction),
///   admin: Principal,
/// ) -> Result(ManagedResult(Nil), Error(AgentError)) {
///   save_schedule(plan, writer, by: admin)
/// }
///
/// pub fn restore_time(
///   plan: Timing(services, message, state),
///   writer: ScheduleWriter(services, transaction),
///   admin: Principal,
/// ) -> Result(ManagedResult(Nil), Error(AgentError)) {
///   delete_schedule_time(plan, writer, by: admin)
/// }
/// ```
pub fn delete_schedule_time(
  plan: Timing(services, message, state),
  writer: ScheduleWriter(services, transaction),
  by person: Principal,
) -> Result(ManagedResult(Nil), Error(AgentError)) {
  run_schedule_edit(DeleteTime(get_timing_name(plan)), writer, person)
}

/// Restore registered schedules in declaration order after startup or reconnect.
/// Inspect every result. A failed load or ambiguous name leaves that plan
/// unresolved and does not prevent recovery of independent plans.
///
/// ### Recover schedules and handle a clock signal <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/host_schedules.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/runtime.{
///   type RuntimeName, type ScheduleRecovery, handle_schedule_tick,
///   restore_schedules,
/// }
/// import dream_agent/schedule.{type ScheduleClock, type Tick}
/// import dream_agent/timer.{type TimerUpdate}
/// import dream_errors.{type Error}
///
/// pub fn recover_clock(
///   name: RuntimeName(services),
///   clock: ScheduleClock,
/// ) -> Result(List(ScheduleRecovery), Error(AgentError)) {
///   restore_schedules(name, clock)
/// }
///
/// pub fn deliver_tick(
///   tick: Tick,
///   name: RuntimeName(services),
///   clock: ScheduleClock,
/// ) -> Result(TimerUpdate(Tick, Error(AgentError)), Error(AgentError)) {
///   handle_schedule_tick(tick, name, clock)
/// }
/// ```
pub fn restore_schedules(
  name: RuntimeName(services),
  clock: ScheduleClock,
) -> Result(List(ScheduleRecovery), Error(AgentError)) {
  use runtime <- try(find_runtime(name))
  let plans = get_schedules(runtime.registry)
  Ok(map(plans, restore_plan(_, name, clock)))
}

/// Route a trusted timer signal through the live registration. Use its original
/// planned time even on early or late delivery. The commit adapter must still
/// verify the stored occurrence, due time and current authority under lock.
///
/// ### Recover schedules and handle a clock signal <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/host_schedules.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/runtime.{
///   type RuntimeName, type ScheduleRecovery, handle_schedule_tick,
///   restore_schedules,
/// }
/// import dream_agent/schedule.{type ScheduleClock, type Tick}
/// import dream_agent/timer.{type TimerUpdate}
/// import dream_errors.{type Error}
///
/// pub fn recover_clock(
///   name: RuntimeName(services),
///   clock: ScheduleClock,
/// ) -> Result(List(ScheduleRecovery), Error(AgentError)) {
///   restore_schedules(name, clock)
/// }
///
/// pub fn deliver_tick(
///   tick: Tick,
///   name: RuntimeName(services),
///   clock: ScheduleClock,
/// ) -> Result(TimerUpdate(Tick, Error(AgentError)), Error(AgentError)) {
///   handle_schedule_tick(tick, name, clock)
/// }
/// ```
pub fn handle_schedule_tick(
  tick: Tick,
  name: RuntimeName(services),
  clock: ScheduleClock,
) -> Result(TimerUpdate(Tick, Error(AgentError)), Error(AgentError)) {
  use _ <- try(find_runtime(name))
  use plan <- try(find_schedule(tick.schedule, name))
  let keeper = create_schedule_keeper(plan, name.config.services, clock)
  Ok(handle_timer(DecisionTimer(tick, tick.planned), keeper))
}

/// Read the harness policy for committed waits on this runtime.
/// Recheck the run version and ownership before parking any worker.
///
/// ### Read the worker idle policy <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/idle_policy.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/runtime.{type IdlePolicy, type Runtime, get_idle_policy}
///
/// pub fn idle_policy(runtime: Runtime(services)) -> IdlePolicy {
///   get_idle_policy(runtime)
/// }
/// ```
pub fn get_idle_policy(runtime: Runtime(services)) -> IdlePolicy {
  runtime.idle
}

/// Decide at wait entry and on timer delivery. Supply monotonic elapsed
/// time since this wait began and an authorized observation of the current
/// waiting process. Use None after resume. Always fence the actual write.
///
/// ### Check a waiting worker before parking <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/parking.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/runtime.{
///   type IdleAction, type Runtime, type WaitingWorker, get_idle_action,
/// }
/// import gleam/option.{type Option}
/// import gleam/time/duration.{type Duration}
///
/// pub fn parking(
///   runtime: Runtime(services),
///   original: WaitingWorker,
///   current: Option(WaitingWorker),
///   elapsed: Duration,
/// ) -> IdleAction {
///   get_idle_action(runtime, waiting: original, current:, elapsed:)
/// }
/// ```
pub fn get_idle_action(
  runtime: Runtime(services),
  waiting original: WaitingWorker,
  current current: Option(WaitingWorker),
  elapsed elapsed: Duration,
) -> IdleAction {
  case current == Some(original) {
    False -> IgnoreTimer
    True -> get_parking_action(runtime.idle, original, elapsed)
  }
}

/// Enter as the final operation of a dedicated worker after committing a
/// wait. Hibernation discards the entire BEAM call stack, including cleanup
/// frames. Release transaction resources first. The driver must validate
/// current authority and ownership before returning a reactivated session.
///
/// ### Hibernate a dedicated waiting worker <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/warm_worker.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/runtime.{
///   type IdleDriver, type Runtime, type WaitingWorker, run_idle_worker,
/// }
///
/// pub fn wait_for_work(
///   runtime: Runtime(services),
///   worker: WaitingWorker,
///   committed: session,
///   driver: IdleDriver(session),
/// ) -> Nil {
///   run_idle_worker(runtime, worker, committed, driver)
/// }
/// ```
pub fn run_idle_worker(
  runtime: Runtime(services),
  original: WaitingWorker,
  committed: session,
  driver: IdleDriver(session),
) -> Nil {
  let policy = get_worker_policy(runtime.idle, driver.override(driver.agent))
  case validate_idle(policy) {
    Error(reason) -> driver.failed(reason)
    Ok(Nil) -> run_wait(policy, original, committed, driver)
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

/// Register live activity and open a child span for the same operation.
/// Pass approved operational names. Keep call IDs, arguments, replies and
/// errors out of telemetry. Propagate the nested trace explicitly.
///
/// ### Trace a live model or tool operation <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/traced_activity.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{type Run}
/// import dream_agent/runtime.{
///   type Runtime, type TracedActivity, run_traced_activity,
/// }
/// import dream_agent/trace.{type Trace}
/// import dream_errors.{type Error}
///
/// pub fn traced_activity(
///   run: Run,
///   runtime: Runtime(services),
///   parent: Trace(handle),
///   activity: TracedActivity,
///   work: fn(Trace(handle)) -> Result(value, Error(AgentError)),
/// ) -> Result(value, Error(AgentError)) {
///   run_traced_activity(
///     run,
///     runtime,
///     path: "lead/helper",
///     doing: activity,
///     parent: parent,
///     during: work,
///   )
/// }
/// ```
pub fn run_traced_activity(
  run: Run,
  runtime: Runtime(services),
  path path: String,
  doing doing: TracedActivity,
  parent parent: Trace(handle),
  during work: fn(Trace(handle)) -> Result(value, Error(AgentError)),
) -> Result(value, Error(AgentError)) {
  let #(activity, operation) =
    describe_activity(doing, get_secrets(runtime.registry))
  run_with_activity(run, runtime, path: path, doing: activity, during: fn() {
    run_span(parent, operation, content: None, work: work)
  })
  |> flatten
}

/// Report the calling worker while it performs the supplied work.
/// Use operational labels only. Leave the scope before parking the run.
/// Worker exit clears its registration even if the callback fails.
///
/// ### Report a provider wait while the worker is live <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/provider_activity.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{type Run}
/// import dream_agent/outcome.{ProviderTurn}
/// import dream_agent/runtime.{type Runtime, WaitingFor, run_with_activity}
/// import dream_errors.{type Error}
///
/// pub fn provider_activity(
///   run: Run,
///   runtime: Runtime(services),
///   wait: fn() -> value,
/// ) -> Result(value, Error(AgentError)) {
///   run_with_activity(
///     run,
///     runtime,
///     path: "lead/helper",
///     doing: WaitingFor(ProviderTurn),
///     during: wait,
///   )
/// }
/// ```
pub fn run_with_activity(
  run: Run,
  runtime: Runtime(services),
  path path: String,
  doing doing: Activity,
  during work: fn() -> value,
) -> Result(value, Error(AgentError)) {
  use Nil <- try(require_unfinished(run))
  let secrets = get_secrets(runtime.registry)
  let activity =
    WorkerActivity(
      run.id,
      run.pin.agent,
      remove_secrets(path, secrets),
      remove_activity_secrets(doing, secrets),
      system_time(),
    )
  run_activity(
    runtime.scope,
    runtime.group,
    runtime.root,
    run.organization,
    activity,
    work,
  )
  |> map_error(handle_missing_runtime)
}

/// Start an authorized drain of the exact runtime instance. The receipt
/// confirms closure of intake after commit. Keep driving admitted work
/// and renewing its lease until the tree can be released.
///
/// ### Close runtime intake <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/close_intake.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/authorization.{type ManagedResult}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/runtime.{
///   type DrainReceipt, type DrainStore, type Runtime, start_drain,
/// }
/// import dream_errors.{type Error}
///
/// pub fn close_intake(
///   runtime: Runtime(services),
///   store: DrainStore(services, transaction),
///   operator: Principal,
/// ) -> Result(ManagedResult(DrainReceipt), Error(AgentError)) {
///   start_drain(runtime, store, by: operator)
/// }
/// ```
pub fn start_drain(
  runtime: Runtime(services),
  store: DrainStore(services, transaction),
  by operator: Principal,
) -> Result(ManagedResult(DrainReceipt), Error(AgentError)) {
  let view = View(runtime, store.access)
  // The authorization store keeps this callback with its transaction.
  let command =
    ManagedStore(view, load_operator, save_operate_record, fn(selected, record) {
      apply_drain(selected, record, store)
    })
  run_authorized(Operate, command, by: operator)
}

/// Audit Operate against the current organization and read only local workers.
/// Publish the result after committing the authorization record. A denied
/// or outstanding review returns its own result without inspecting workers.
///
/// ### Read local activity under current operator authority <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/observe_workers.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/authorization.{type ManagedResult}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/runtime.{
///   type LiveAccess, type LiveRun, type Runtime, get_live_runs,
/// }
/// import dream_errors.{type Error}
///
/// pub fn observe_workers(
///   runtime: Runtime(services),
///   access: LiveAccess(transaction),
///   operator: Principal,
/// ) -> Result(ManagedResult(List(LiveRun)), Error(AgentError)) {
///   get_live_runs(runtime, access, by: operator)
/// }
/// ```
pub fn get_live_runs(
  runtime: Runtime(services),
  access: LiveAccess(transaction),
  by operator: Principal,
) -> Result(ManagedResult(List(LiveRun)), Error(AgentError)) {
  let view = View(runtime, access)
  let store =
    ManagedStore(view, load_operator, save_operate_record, get_workers)
  run_authorized(Operate, store, by: operator)
}

/// Read authorized aggregates at a caller-supplied observation time.
///
/// ### Read private worker measurements <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/live_snapshot.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/authorization.{type ManagedResult}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/runtime.{
///   type LiveAccess, type LiveMetrics, type Runtime, get_live_metrics,
/// }
/// import dream_errors.{type Error}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn sample_workers(
///   runtime: Runtime(services),
///   access: LiveAccess(transaction),
///   operator: Principal,
///   now: Timestamp,
/// ) -> Result(ManagedResult(LiveMetrics), Error(AgentError)) {
///   get_live_metrics(runtime, access, by: operator, at: now)
/// }
/// ```
pub fn get_live_metrics(
  runtime: Runtime(services),
  access: LiveAccess(transaction),
  by operator: Principal,
  at now: Timestamp,
) -> Result(ManagedResult(LiveMetrics), Error(AgentError)) {
  let view = View(runtime, access)
  let store =
    ManagedStore(view, load_operator, save_operate_record, fn(scope, record) {
      load_metrics(scope, record, now)
    })
  run_authorized(Operate, store, by: operator)
}

/// Use a trusted timer configured by the harness. Supply a fresh transaction
/// and an observation time on each tick. Export only the applied measurements
/// after commit. Keep authorization errors and review requests private.
/// Unregister the source during shutdown before stopping the runtime.
///
/// ### Register and release a measurement source <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/metric_source.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/runtime.{
///   type MetricSource, type MetricTimer, type Runtime, start_metrics, stop_metrics,
/// }
///
/// pub fn register_source(
///   runtime: Runtime(services),
///   timer: MetricTimer(transaction, handle, problem),
///   operator: Principal,
/// ) -> Result(MetricSource(handle, problem), problem) {
///   start_metrics(runtime, timer, by: operator)
/// }
///
/// pub fn release_source(
///   source: MetricSource(handle, problem),
/// ) -> Result(Nil, problem) {
///   stop_metrics(source)
/// }
/// ```
pub fn start_metrics(
  runtime: Runtime(services),
  timer: MetricTimer(transaction, handle, problem),
  by operator: Principal,
) -> Result(MetricSource(handle, problem), problem) {
  // The timer stores this callback for subsequent samples.
  use handle <- try(
    timer.register(fn(access, now) {
      get_live_metrics(runtime, access, by: operator, at: now)
    }),
  )
  Ok(MetricSource(handle, timer.unregister))
}

/// Release the original registration. Preserve any timer failure.
///
/// ### Register and release a measurement source <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/metric_source.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/runtime.{
///   type MetricSource, type MetricTimer, type Runtime, start_metrics, stop_metrics,
/// }
///
/// pub fn register_source(
///   runtime: Runtime(services),
///   timer: MetricTimer(transaction, handle, problem),
///   operator: Principal,
/// ) -> Result(MetricSource(handle, problem), problem) {
///   start_metrics(runtime, timer, by: operator)
/// }
///
/// pub fn release_source(
///   source: MetricSource(handle, problem),
/// ) -> Result(Nil, problem) {
///   stop_metrics(source)
/// }
/// ```
pub fn stop_metrics(
  source: MetricSource(handle, problem),
) -> Result(Nil, problem) {
  source.unregister(source.handle)
}

fn run_schedule_edit(
  change: ScheduleChange,
  writer: ScheduleWriter(services, transaction),
  person: Principal,
) -> Result(ManagedResult(Nil), Error(AgentError)) {
  use _plan <- try(find_schedule(change.name, writer.runtime))
  let edit = ScheduleEdit(writer, change)
  let store =
    ManagedStore(
      edit,
      load_schedule_editor,
      save_schedule_verdict,
      apply_schedule_edit,
    )
  run_authorized(ChangeSchedule, store, by: person)
}

fn load_schedule_editor(
  edit: ScheduleEdit(services, transaction),
  _operation: Operation,
  person: Principal,
) -> Result(ManagedAuthority, Error(AgentError)) {
  let store = edit.store
  use current <- try(store.load_editor(store.transaction, person))
  use Nil <- try(validate_editor(current, person))
  Ok(current)
}

fn save_schedule_verdict(
  edit: ScheduleEdit(services, transaction),
  record: AuditRecord(Operation),
) -> Result(Nil, Error(AgentError)) {
  edit.store.record(edit.store.transaction, edit.change, record)
}

fn apply_schedule_edit(
  edit: ScheduleEdit(services, transaction),
  record: AuditRecord(Operation),
) -> Result(Nil, Error(AgentError)) {
  edit.store.apply(edit.store.transaction, edit.change, record)
}

fn get_schedule_name(plan: SchedulePlan(services)) -> String {
  plan.name
}

fn restore_plan(
  plan: SchedulePlan(services),
  name: RuntimeName(services),
  clock: ScheduleClock,
) -> ScheduleRecovery {
  ScheduleRecovery(plan.name, restore_occurrences(plan.name, name, clock))
}

fn restore_occurrences(
  schedule: String,
  name: RuntimeName(services),
  clock: ScheduleClock,
) -> Result(List(TimerUpdate(Tick, Error(AgentError))), Error(AgentError)) {
  use plan <- try(find_schedule(schedule, name))
  create_schedule_keeper(plan, name.config.services, clock) |> restore_timers
}

fn find_schedule(
  schedule: String,
  name: RuntimeName(services),
) -> Result(SchedulePlan(services), Error(AgentError)) {
  case get(name.schedules, schedule) {
    Ok([plan]) -> Ok(plan)
    Ok(_) -> Error(create_error(ConfigInvalid(DuplicateSchedule(schedule))))
    Error(Nil) -> Error(create_error(ConfigInvalid(UnknownSchedule(schedule))))
  }
}

fn load_metrics(
  view: View(s, t),
  record: AuditRecord(Operation),
  now: Timestamp,
) -> Result(LiveMetrics, Error(AgentError)) {
  use rows <- try(load_snapshots(view, record))
  let start =
    Observations(now, empty_set(), LiveMetrics(empty_dict(), None, None, None))
  Ok(fold(rows, start, add_snapshot).metrics)
}

fn add_snapshot(state: Observations, row: Snapshot) -> Observations {
  let #(worker, _, bytes, waiting, _) = row
  let current = state.metrics
  let runs = case contains(state.seen, worker.id) {
    True -> current.runs
    False -> upsert(current.runs, worker.agent, add_run)
  }
  let metrics =
    LiveMetrics(
      runs,
      get_peak(current.largest_memory_bytes, bytes),
      get_peak(current.longest_mailbox, waiting),
      get_wait(current.longest_provider_wait, worker, state.at),
    )
  Observations(state.at, insert(state.seen, worker.id), metrics)
}

fn add_run(previous: Option(Int)) -> Int {
  case previous {
    None -> 1
    Some(count) -> count + 1
  }
}

fn get_peak(previous: Option(Int), current: Int) -> Option(Int) {
  case previous {
    None -> Some(current)
    Some(value) -> Some(max(value, current))
  }
}

fn get_wait(
  previous: Option(Duration),
  worker: Worker,
  at: Timestamp,
) -> Option(Duration) {
  case worker.doing {
    WaitingFor(ProviderTurn) ->
      get_longest_wait(previous, difference(worker.since, at))
    _ -> previous
  }
}

fn get_longest_wait(
  previous: Option(Duration),
  elapsed: Duration,
) -> Option(Duration) {
  case previous {
    None -> Some(elapsed)
    Some(other) -> from_result(maximum([other, elapsed], compare))
  }
}

fn require_unfinished(run: Run) -> Result(Nil, Error(AgentError)) {
  case run.status {
    Finished(outcome) -> Error(create_error(RunFinished(outcome)))
    _ -> Ok(Nil)
  }
}

fn load_operator(
  view: View(services, transaction),
  _operation: Operation,
  operator: Principal,
) -> Result(ManagedAuthority, Error(AgentError)) {
  let access = view.access
  use authority <- try(access.load(access.transaction, operator))
  case authority.organization == operator.organization {
    True -> Ok(authority)
    False ->
      Ok(Inactive(
        authority.actor,
        operator.organization,
        authority.owner,
        "The operator belongs to another organization.",
      ))
  }
}

fn save_operate_record(
  view: View(services, transaction),
  record: AuditRecord(Operation),
) -> Result(Nil, Error(AgentError)) {
  let access = view.access
  access.record(access.transaction, record)
}

fn apply_drain(
  view: View(services, transaction),
  record: AuditRecord(Operation),
  store: DrainStore(services, transaction),
) -> Result(DrainReceipt, Error(AgentError)) {
  case is_alive(view.runtime.root) {
    False -> Error(create_error(RuntimeNotFound))
    True -> store.close_intake(view.access.transaction, view.runtime, record)
  }
}

fn get_workers(
  view: View(services, transaction),
  record: AuditRecord(Operation),
) -> Result(List(LiveRun), Error(AgentError)) {
  use rows <- try(load_snapshots(view, record))
  Ok(map(rows, build_live_run))
}

fn load_snapshots(
  view: View(s, t),
  record: AuditRecord(Operation),
) -> Result(List(Snapshot), Error(AgentError)) {
  let runtime = view.runtime
  get_snapshots(
    runtime.scope,
    runtime.group,
    runtime.root,
    record.action.organization,
  )
  |> map_error(handle_missing_runtime)
}

fn build_live_run(snapshot: Snapshot) -> LiveRun {
  let #(worker, node, memory, waiting, work) = snapshot
  LiveRun(
    worker.id,
    worker.path,
    node,
    worker.doing,
    worker.since,
    memory,
    waiting,
    work,
  )
}

fn remove_activity_secrets(activity: Activity, secrets: Secrets) -> Activity {
  case activity {
    CallingModel(provider, model) ->
      CallingModel(
        remove_secrets(provider, secrets),
        remove_secrets(model, secrets),
      )
    RunningTool(tool, call) ->
      RunningTool(remove_secrets(tool, secrets), remove_secrets(call, secrets))
    ApplyingFunction(name) -> ApplyingFunction(remove_secrets(name, secrets))
    WaitingFor(WaitingForTask(server, task)) ->
      WaitingFor(WaitingForTask(
        remove_secrets(server, secrets),
        remove_secrets(task, secrets),
      ))
    _ -> activity
  }
}

fn handle_missing_runtime(_cause: Nil) -> Error(AgentError) {
  create_error(RuntimeNotFound)
}

@external(erlang, "dream_agent_scope_ffi", "run_activity")
fn run_activity(
  scope: Name(Nil),
  group: Reference,
  root: Pid,
  organization: String,
  activity: Worker,
  work: fn() -> value,
) -> Result(value, Nil)

@external(erlang, "dream_agent_scope_ffi", "get_snapshots")
fn get_snapshots(
  scope: Name(Nil),
  group: Reference,
  root: Pid,
  organization: String,
) -> Result(List(Snapshot), Nil)

fn validate_settings(
  config: RuntimeConfig(services),
) -> Result(Registry(services), Error(AgentError)) {
  use _ <- try(validate_restart(config.restart))
  use _ <- try(validate_shutdown(config.registry_shutdown))
  use Nil <- try(validate_idle(config.idle))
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

fn validate_idle(policy: IdlePolicy) -> Result(Nil, Error(AgentError)) {
  case policy {
    ParkImmediately -> Ok(Nil)
    KeepWarmFor(duration) -> validate_warm_duration(duration)
  }
}

fn validate_warm_duration(
  duration: Duration,
) -> Result(Nil, Error(AgentError)) {
  // Duration comparison uses magnitude. Inspect the signed components
  // without truncating fractional seconds.
  let #(seconds, nanos) = to_seconds_and_nanoseconds(duration)
  case seconds * 1_000_000_000 + nanos > 0 {
    True -> Ok(Nil)
    False -> Error(create_error(ConfigInvalid(InvalidWarmDuration(duration))))
  }
}

fn validate_restart(policy: RestartPolicy) -> Result(Nil, Error(AgentError)) {
  case policy {
    AllowRestarts(count, _) if count <= 0 ->
      Error(create_error(ConfigInvalid(InvalidRestartCount(count))))
    StopOnFirstRestart(period) | AllowRestarts(_, period) if period <= 0 ->
      Error(create_error(ConfigInvalid(InvalidRestartPeriod(period))))
    _ -> Ok(Nil)
  }
}

fn get_restart_intensity(policy: RestartPolicy) -> Int {
  case policy {
    StopOnFirstRestart(_) -> 0
    AllowRestarts(count, _) -> count
  }
}

fn get_restart_period(policy: RestartPolicy) -> Int {
  case policy {
    StopOnFirstRestart(period) | AllowRestarts(_, period) -> period
  }
}

fn validate_shutdown(
  shutdown: RegistryShutdown,
) -> Result(Nil, Error(AgentError)) {
  case shutdown {
    ShutdownGrace(ms) if ms <= 0 ->
      Error(create_error(ConfigInvalid(InvalidRegistryShutdown(ms))))
    _ -> Ok(Nil)
  }
}

fn get_shutdown_milliseconds(shutdown: RegistryShutdown) -> Int {
  case shutdown {
    NoShutdownGrace -> 0
    ShutdownGrace(ms) -> ms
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
  Ok(Runtime(root.pid, name.registry, name.scope, name.group, name.config.idle))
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
      child_type: Worker(get_shutdown_milliseconds(
        name.config.registry_shutdown,
      )),
    )
  new(strategy: RestForOne)
  |> restart_tolerance(
    intensity: get_restart_intensity(policy),
    period: get_restart_period(policy),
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

fn describe_activity(doing: TracedActivity, secrets: Secrets) {
  case doing {
    TraceModel(model) -> #(
      CallingModel(model.provider, model.id),
      ModelCall(
        Model(
          ..model,
          provider: remove_secrets(model.provider, secrets),
          id: remove_secrets(model.id, secrets),
        ),
      ),
    )
    TraceTool(name, call_id) -> #(
      RunningTool(name, call_id),
      ToolExecution(remove_secrets(name, secrets)),
    )
  }
}

fn get_parking_action(
  policy: IdlePolicy,
  worker: WaitingWorker,
  elapsed: Duration,
) -> IdleAction {
  case policy {
    ParkImmediately -> ParkWorker(worker)
    KeepWarmFor(duration) -> get_warm_action(duration, worker, elapsed)
  }
}

fn get_warm_action(
  duration: Duration,
  worker: WaitingWorker,
  elapsed: Duration,
) -> IdleAction {
  case compare(elapsed, duration) {
    Lt -> StayWarm(subtract(duration, elapsed))
    _ -> ParkWorker(worker)
  }
}

fn get_worker_policy(
  configured: IdlePolicy,
  selected: Option(IdlePolicy),
) -> IdlePolicy {
  case selected {
    None -> configured
    Some(policy) -> policy
  }
}

fn run_wait(
  policy: IdlePolicy,
  original: WaitingWorker,
  committed: session,
  driver: IdleDriver(session),
) -> Nil {
  case driver.refresh(original, committed) {
    Error(reason) -> driver.failed(reason)
    Ok(WorkerReplaced) -> Nil
    Ok(Reactivated(restored)) -> driver.resume(restored)
    Ok(StillWaiting(current, refreshed)) ->
      handle_wait(policy, original, current, refreshed, driver)
  }
}

fn handle_wait(
  policy: IdlePolicy,
  original: WaitingWorker,
  current: WaitingWorker,
  session: session,
  driver: IdleDriver(session),
) -> Nil {
  let action = case original == current {
    False -> IgnoreTimer
    True -> get_parking_action(policy, original, driver.elapsed())
  }
  apply_idle_action(action, policy, original, session, driver)
}

fn apply_idle_action(
  action: IdleAction,
  policy: IdlePolicy,
  original: WaitingWorker,
  session: session,
  driver: IdleDriver(session),
) -> Nil {
  case action {
    IgnoreTimer -> Nil
    ParkWorker(worker) -> save_park(worker, driver)
    StayWarm(remaining) ->
      start_hibernation(remaining, policy, original, session, driver)
  }
}

fn save_park(worker: WaitingWorker, driver: IdleDriver(session)) -> Nil {
  case driver.park(worker) {
    Ok(Nil) -> Nil
    Error(reason) -> driver.failed(reason)
  }
}

fn start_hibernation(
  remaining: Duration,
  policy: IdlePolicy,
  worker: WaitingWorker,
  session: session,
  driver: IdleDriver(session),
) -> Nil {
  driver.arm(worker, remaining)
  run_hibernation(fn() { handle_wake(policy, worker, session, driver) })
}

fn handle_wake(
  policy: IdlePolicy,
  worker: WaitingWorker,
  session: session,
  driver: IdleDriver(session),
) -> Nil {
  driver.consume()
  run_wait(policy, worker, session, driver)
}

@external(erlang, "dream_agent_idle_ffi", "hibernate")
fn run_hibernation(continuation: fn() -> Nil) -> Nil

fn save_consent(
  writer: StandInWriter(connection),
  owner: Principal,
  change: StandInChange,
) -> Result(Nil, Error(AgentError)) {
  use recorded <- try(writer.save(writer.connection, owner, change))
  case recorded == change {
    True -> Ok(Nil)
    False -> Error(create_error(StandInChanged))
  }
}

fn require_consent(
  saved: StandIn,
  key: StandInKey,
) -> Result(StandIn, Error(AgentError)) {
  case match_consent(saved, key) {
    True -> Ok(saved)
    False -> Error(create_error(StandInUnavailable))
  }
}

fn match_consent(saved: StandIn, key: StandInKey) -> Bool {
  let actual = #(saved.key, saved.owner.organization, saved.owner.id)
  let expected = #(key, key.organization, key.owner)
  case
    actual == expected,
    saved.withdrawn_at,
    compare_time(saved.checked_at, saved.expires_at)
  {
    True, None, Lt -> True
    _, _, _ -> False
  }
}
