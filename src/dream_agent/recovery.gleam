//// Rebuild a scoped run journal without invoking a model, tool or supervisor.
//// The adapter reads committed facts and checks the current audience first.
//// Scheduling and authority to dispatch belong to separate transactions.

import dream_access.{type Principal}
import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{
  type Definition, type Pin, type Registry, type StoredInput, Pin,
  deserialize_input,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{
  type ForkPoint, type InputKey, type InputSource, type RecordedInput, type Run,
  type SessionOrder, FinishedStep, RecordedInput,
}
import dream_agent/failure.{InvalidCrashThreshold}
import dream_agent/identity.{type RunId, type SessionId}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/outcome.{
  type Driver, type Outcome, type RunStatus, type StepKind, Automatic,
  ConfigInvalid, ContentRemoved, CrashThresholdReached, DefinitionUnavailable,
  Failed, Finished, HistoryDenied, Manual, Ready, RunChanged, Running,
  UserMessageStep, Waiting,
}
import dream_agent/replay.{
  type Access, type Binding, type Entry, type Replay, AgentDefinition,
  ContentUnavailable, RequireDefinition, RunClosed, UseRecorded, Withhold,
  build_replay,
}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}
import gleam/list.{all, reverse, strict_zip, try_fold}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error, try}
import gleam/set.{type Set, contains, insert, new}

/// Count unexpected process deaths per run. This is separate from the
/// supervisor restart policy and from decisions to retry individual effects.
pub opaque type CrashThreshold {
  /// The application chooses the number explicitly.
  CrashThreshold(count: Int)
}

/// A committed fact and its access decision under current permissions.
pub type JournalStep(output) {
  /// A session can contain other runs. Keep the original positions.
  JournalStep(
    organization: String,
    session: SessionId,
    run: RunId,
    sequence: Int,
    binding: Binding,
    access: Access,
    entry: Entry(output),
  )
}

/// One immutable source link from the fork prefix. Preserve the history
/// position even when it differs from the original journal sequence.
pub type ForkLink {
  /// Look up the original definition, kind and key at the recorded source.
  ForkLink(
    position: Int,
    session: SessionId,
    run: RunId,
    sequence: Int,
    binding: Binding,
    point: ForkPoint,
  )
}

/// An authorized fact at the original position. Resolve display replacements
/// separately from actual effects, action revisions, approvals and receipts.
pub type ForkBody(value) {
  /// The effective typed input and its original delivery identity.
  ForkInput(source: InputSource, value: StoredInput)
  /// Preserve the actual recorded kind and evidence.
  ForkFact(kind: StepKind, fact: value)
}

/// Load expected links and source facts independently in one authorized
/// snapshot. Never derive the expected prefix from a filtered result.
pub type ForkHistory(value) {
  /// Keep nested source coordinates, the effective order and the input cut.
  ForkHistory(
    key: InputKey,
    order: SessionOrder,
    cut: Int,
    input_position: Int,
    links: List(ForkLink),
    steps: List(JournalStep(ForkBody(value))),
  )
}

/// The checked input and completed facts, with no dispatch authority.
pub type ForkRecovery(input, output, value) {
  /// Supply the recording to the continuation store. Recheck at acceptance.
  ForkRecovery(
    recording: RecordedInput(input, output),
    input: input,
    completed: List(#(ForkLink, ForkBody(value))),
  )
}

type Prefix(value) {
  Prefix(
    key: InputKey,
    input_position: Int,
    sources: Set(#(SessionId, Int)),
    previous: Option(Int),
    input: Option(StoredInput),
    reversed: List(#(ForkLink, ForkBody(value))),
  )
}

/// Work already checked for this run under its stored session order.
pub type EligibleWork {
  /// Preserve the durable trigger even if several target the same run.
  EligibleWork(organization: String, root: RunId, target: RunId, trigger: Uuid)
}

/// The store must supply the current run and journal in one consistent read.
pub type Snapshot(output) {
  /// Include every wait and pending effect even if its content was removed.
  Snapshot(
    run: Run,
    root: RunId,
    crash_count: Int,
    threshold: CrashThreshold,
    steps: List(JournalStep(output)),
    eligible: List(EligibleWork),
  )
}

/// How to revisit the run after reconciling the journal.
pub type Readiness {
  /// A closed run stays closed even when late evidence is available.
  StayClosed
  /// Complete the pending failure under the current claim before other work.
  FinishFailure(outcome: Outcome)
  /// No eligible work has satisfied the wait.
  StayParked
  /// A manual driver still needs an explicit request.
  AwaitAdvance
  /// The automatic driver may check current authority and capacity.
  CheckAdmission
}

/// A recovery instruction for one original step.
pub type PlannedStep(output) {
  /// Positions refer to the original session journal.
  PlannedStep(sequence: Int, replay: Replay(output))
}

/// Recovery preserves the durable state and gives no authority to dispatch.
pub type Recovery(output) {
  /// Reconcile every planned step before considering further work.
  Recovery(
    run: Run,
    root: RunId,
    steps: List(PlannedStep(output)),
    eligible: List(EligibleWork),
    readiness: Readiness,
  )
}

/// Validate the configured crash threshold before starting a managed run.
///
/// ### Validate the managed crash threshold <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recovery_policy.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/recovery.{create_crash_threshold, get_crash_threshold}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn recovery_policy(configured: Int) -> Result(Int, Error(AgentError)) {
///   use threshold <- try(create_crash_threshold(configured))
///   Ok(get_crash_threshold(threshold))
/// }
/// ```
pub fn create_crash_threshold(
  count: Int,
) -> Result(CrashThreshold, Error(AgentError)) {
  // PostgreSQL integer is the existing representation of crash_count.
  case count > 0, count <= 2_147_483_647 {
    True, True -> Ok(CrashThreshold(count))
    _, _ -> Error(create_error(ConfigInvalid(InvalidCrashThreshold(count))))
  }
}

/// Persist the selected threshold with this run.
///
/// ### Validate the managed crash threshold <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recovery_policy.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/recovery.{create_crash_threshold, get_crash_threshold}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn recovery_policy(configured: Int) -> Result(Int, Error(AgentError)) {
///   use threshold <- try(create_crash_threshold(configured))
///   Ok(get_crash_threshold(threshold))
/// }
/// ```
pub fn get_crash_threshold(threshold: CrashThreshold) -> Int {
  threshold.count
}

/// Validate scope and order before returning the replay plan. The adapter
/// must resolve the exact registration, current permissions and outstanding
/// exposure for each recorded step. A listener notification is never work.
///
/// ### Restore a run from authorized journal facts <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recover_journal.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/recovery.{type Recovery, type Snapshot, restore_run}
/// import dream_errors.{type Error}
///
/// pub fn recover_journal(
///   committed: Snapshot(output),
/// ) -> Result(Recovery(output), Error(AgentError)) {
///   restore_run(committed)
/// }
/// ```
pub fn restore_run(
  snapshot: Snapshot(output),
) -> Result(Recovery(output), Error(AgentError)) {
  let run = snapshot.run
  use Nil <- try(validate_work(snapshot.eligible, run, snapshot.root))
  use steps <- try(walk_steps(snapshot.steps, run, None, []))
  Ok(Recovery(
    run,
    snapshot.root,
    steps,
    snapshot.eligible,
    get_readiness(snapshot),
  ))
}

/// Reconstruct an authorized fork before admitting its continuation.
/// Verify the original links, recorded completion at the cut and pinned
/// input codec. Keep the branch paused on failure. This invokes no tool.
///
/// ### Recover a compatible fork <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recover_branch.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition, type Registry}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/recovery.{type ForkHistory, type ForkRecovery, restore_fork}
/// import dream_errors.{type Error}
///
/// pub fn recover_branch(
///   history: ForkHistory(value),
///   registry: Registry(services),
///   agent: AgentBinding(services, input, output),
///   definition: Definition(input, output),
///   person: Principal,
/// ) -> Result(ForkRecovery(input, output, value), Error(AgentError)) {
///   restore_fork(history, registry, agent:, definition:, by: person)
/// }
/// ```
pub fn restore_fork(
  history: ForkHistory(value),
  registry: Registry(services),
  agent agent: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
  by person: Principal,
) -> Result(ForkRecovery(input, output, value), Error(AgentError)) {
  use Nil <- try(require_scope(history.key, person))
  use rows <- try(
    strict_zip(history.links, history.steps) |> map_error(missing_source),
  )
  let empty = Prefix(history.key, history.input_position, new(), None, None, [])
  use prefix <- try(try_fold(rows, empty, add_source))
  use stored <- try(require_input(prefix, history.cut))
  use value <- try(deserialize_input(stored, registry, of: agent, definition:))
  let recorded = RecordedInput(history.key, history.order, stored, definition)
  Ok(ForkRecovery(recorded, value, reverse(prefix.reversed)))
}

fn require_scope(
  key: InputKey,
  person: Principal,
) -> Result(Nil, Error(AgentError)) {
  case key.organization == person.organization {
    True -> Ok(Nil)
    False -> Error(create_error(HistoryDenied("Fork unavailable")))
  }
}

fn missing_source(_missing: Nil) -> Error(AgentError) {
  create_error(RunChanged)
}

fn add_source(
  prefix: Prefix(value),
  row: #(ForkLink, JournalStep(ForkBody(value))),
) -> Result(Prefix(value), Error(AgentError)) {
  let #(link, step) = row
  use Nil <- try(validate_source(prefix, link, step))
  use body <- try(require_body(link, step))
  use input <- try(get_input(prefix, link, body))
  let sources = insert(prefix.sources, #(link.session, link.sequence))
  Ok(
    Prefix(..prefix, sources:, previous: Some(link.position), input:, reversed: [
      #(link, body),
      ..prefix.reversed
    ]),
  )
}

fn validate_source(
  prefix: Prefix(value),
  link: ForkLink,
  step: JournalStep(ForkBody(value)),
) -> Result(Nil, Error(AgentError)) {
  let expected = #(
    prefix.key.organization,
    link.session,
    link.run,
    link.sequence,
    link.binding,
  )
  let actual = #(
    step.organization,
    step.session,
    step.run,
    step.sequence,
    step.binding,
  )
  let reused = contains(prefix.sources, #(link.session, link.sequence))
  case
    reused,
    expected == actual,
    prefix.key.session != link.session,
    is_later(link.position, prefix.previous)
  {
    False, True, True, True -> Ok(Nil)
    _, _, _, _ -> Error(create_error(RunChanged))
  }
}

fn require_body(
  link: ForkLink,
  step: JournalStep(ForkBody(value)),
) -> Result(ForkBody(value), Error(AgentError)) {
  case build_replay(step.entry, pinned: link.binding, under: step.access) {
    UseRecorded(body) -> validate_body(link, body)
    ContentUnavailable -> Error(create_error(ContentRemoved))
    RequireDefinition -> Error(create_error(DefinitionUnavailable))
    Withhold -> Error(create_error(HistoryDenied("Fork unavailable")))
    _ -> Error(create_error(RunChanged))
  }
}

fn validate_body(
  link: ForkLink,
  body: ForkBody(value),
) -> Result(ForkBody(value), Error(AgentError)) {
  case link.point, body {
    FinishedStep(UserMessageStep), ForkInput(_, _) -> Ok(body)
    FinishedStep(expected), ForkFact(kind, _) if expected == kind -> Ok(body)
    _, _ -> Error(create_error(RunChanged))
  }
}

fn get_input(
  prefix: Prefix(value),
  link: ForkLink,
  body: ForkBody(value),
) -> Result(Option(StoredInput), Error(AgentError)) {
  case link.position == prefix.input_position, body, link.binding {
    False, _, _ -> Ok(prefix.input)
    True, ForkInput(source, stored), AgentDefinition(agent, version) ->
      validate_input(prefix.key, source, stored, Pin(agent, version))
    _, _, _ -> Error(create_error(RunChanged))
  }
}

fn validate_input(
  key: InputKey,
  source: InputSource,
  stored: StoredInput,
  pin: Pin,
) -> Result(Option(StoredInput), Error(AgentError)) {
  case key.source == source, stored.pin == pin {
    True, True -> Ok(Some(stored))
    _, _ -> Error(create_error(RunChanged))
  }
}

fn require_input(
  prefix: Prefix(value),
  cut: Int,
) -> Result(StoredInput, Error(AgentError)) {
  case prefix.previous, prefix.input {
    Some(last), Some(value) if last == cut -> Ok(value)
    _, _ -> Error(create_error(RunChanged))
  }
}

fn validate_work(
  work: List(EligibleWork),
  run: Run,
  root: RunId,
) -> Result(Nil, Error(AgentError)) {
  case all(work, is_current(_, run, root)) {
    True -> Ok(Nil)
    False -> Error(create_mismatch(run.id))
  }
}

fn is_current(work: EligibleWork, run: Run, root: RunId) -> Bool {
  #(work.organization, work.root, work.target)
  == #(run.organization, root, run.id)
}

fn walk_steps(
  remaining: List(JournalStep(output)),
  run: Run,
  previous: Option(Int),
  plans: List(PlannedStep(output)),
) -> Result(List(PlannedStep(output)), Error(AgentError)) {
  case remaining {
    [] -> Ok(reverse(plans))
    [step, ..rest] -> {
      use Nil <- try(validate_step(step, run, previous))
      let access = get_access(run.status, step.access)
      let plan = build_replay(step.entry, pinned: step.binding, under: access)
      let item = PlannedStep(step.sequence, plan)
      walk_steps(rest, run, Some(step.sequence), [item, ..plans])
    }
  }
}

fn validate_step(
  step: JournalStep(output),
  run: Run,
  previous: Option(Int),
) -> Result(Nil, Error(AgentError)) {
  let scope = #(run.organization, run.session_id, run.id)
  let source = #(step.organization, step.session, step.run)
  case scope == source, is_later(step.sequence, previous) {
    True, True -> Ok(Nil)
    _, _ -> Error(create_mismatch(run.id))
  }
}

fn is_later(sequence: Int, previous: Option(Int)) -> Bool {
  case previous {
    None -> True
    Some(prior) -> sequence > prior
  }
}

fn get_access(status: RunStatus, access: Access) -> Access {
  case status {
    Finished(_) -> RunClosed
    Ready | Running | Waiting(_) -> access
  }
}

fn get_readiness(snapshot: Snapshot(output)) -> Readiness {
  case snapshot.run.status, snapshot.crash_count >= snapshot.threshold.count {
    Finished(_), _ -> StayClosed
    _, True ->
      FinishFailure(Failed(CrashThresholdReached(snapshot.crash_count)))
    _, False ->
      get_schedule(snapshot.run.status, snapshot.run.driver, snapshot.eligible)
  }
}

fn get_schedule(
  status: RunStatus,
  driver: Driver,
  eligible: List(EligibleWork),
) -> Readiness {
  case status, driver, eligible {
    Waiting(_), _, [] -> StayParked
    _, Manual, _ -> AwaitAdvance
    _, Automatic, _ -> CheckAdmission
  }
}

fn create_mismatch(id: RunId) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(Some(id), None, RunChanged))
}
