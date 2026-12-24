//// Rebuild a scoped run journal without invoking a model, tool or supervisor.
//// The adapter reads committed facts and checks the current audience first.
//// Scheduling and authority to dispatch belong to separate transactions.

import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{type Run}
import dream_agent/failure.{InvalidCrashThreshold}
import dream_agent/identity.{type RunId, type SessionId}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/outcome.{
  type Driver, type Outcome, type RunStatus, Automatic, ConfigInvalid,
  CrashThresholdReached, Failed, Finished, Manual, Ready, RunChanged, Running,
  Waiting,
}
import dream_agent/replay.{
  type Access, type Binding, type Entry, type Replay, RunClosed, build_replay,
}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}
import gleam/list.{all, reverse}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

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
