//// Restore durable decision timers using a trusted clock and store.
//// A delivery is a hint. Only a committed, current timer can change a decision.

import gleam/list.{map}
import gleam/order.{Eq, Gt, Lt}
import gleam/result.{try}
import gleam/time/timestamp.{type Timestamp, compare}

/// A persisted deadline. The key identifies the scoped timer in the store.
pub type DecisionTimer(key) {
  /// Preserve this identity on delivery, even after a reconnect.
  DecisionTimer(key: key, fire_at: Timestamp)
}

/// The result of checking a due timer inside the transaction.
pub type TimerOutcome {
  /// The timer action, history and any resulting wake-up committed together.
  Fired
  /// The locked row was no longer eligible.
  Inactive
}

/// Bind scheduling and persistence without installing a polling loop.
pub type TimerKeeper(key, problem) {
  /// Load active rows, read the clock, arm a future delivery and conditionally
  /// commit a due row. Each callback operates under the same trusted scope.
  TimerKeeper(
    load: fn() -> Result(List(DecisionTimer(key)), problem),
    now: fn() -> Timestamp,
    arm: fn(DecisionTimer(key)) -> Result(Nil, problem),
    fire: fn(key, Timestamp) -> Result(TimerOutcome, problem),
  )
}

/// Inspect every result. Failure of one deadline does not discard another.
pub type TimerUpdate(key, problem) {
  /// A future notification was registered.
  Armed(key: key)
  /// The store checked the deadline, decision version and closure state.
  Checked(key: key, outcome: TimerOutcome)
  /// The scheduling adapter failed to register a notification.
  ArmFailed(key: key, reason: problem)
  /// The store could not confirm the transition. Inspect committed history.
  FireFailed(key: key, reason: problem)
}

/// Read active timers at startup and on reconnect. Observe the clock for
/// each row, including those that became due while restoring earlier rows.
///
/// ### Restore a decision timeline <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/decision_timers.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/timer.{
///   type DecisionTimer, type TimerKeeper, type TimerUpdate, handle_timer,
///   restore_timers,
/// }
///
/// pub fn recover(
///   keeper: TimerKeeper(key, problem),
/// ) -> Result(List(TimerUpdate(key, problem)), problem) {
///   restore_timers(keeper)
/// }
///
/// pub fn wake(
///   timer: DecisionTimer(key),
///   keeper: TimerKeeper(key, problem),
/// ) -> TimerUpdate(key, problem) {
///   handle_timer(timer, keeper)
/// }
/// ```
pub fn restore_timers(
  keeper: TimerKeeper(key, problem),
) -> Result(List(TimerUpdate(key, problem)), problem) {
  use timers <- try(keeper.load())
  Ok(map(timers, handle_timer(_, keeper)))
}

/// Recheck the clock on delivery. The store must recheck eligibility under
/// lock before committing any transition. An early signal only arms the timer.
///
/// ### Restore a decision timeline <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/decision_timers.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/timer.{
///   type DecisionTimer, type TimerKeeper, type TimerUpdate, handle_timer,
///   restore_timers,
/// }
///
/// pub fn recover(
///   keeper: TimerKeeper(key, problem),
/// ) -> Result(List(TimerUpdate(key, problem)), problem) {
///   restore_timers(keeper)
/// }
///
/// pub fn wake(
///   timer: DecisionTimer(key),
///   keeper: TimerKeeper(key, problem),
/// ) -> TimerUpdate(key, problem) {
///   handle_timer(timer, keeper)
/// }
/// ```
pub fn handle_timer(
  timer: DecisionTimer(key),
  keeper: TimerKeeper(key, problem),
) -> TimerUpdate(key, problem) {
  let observed = keeper.now()
  case compare(observed, timer.fire_at) {
    Lt -> run_schedule(timer, keeper)
    Eq | Gt -> run_due_timer(timer.key, keeper, observed)
  }
}

fn run_schedule(
  timer: DecisionTimer(key),
  keeper: TimerKeeper(key, problem),
) -> TimerUpdate(key, problem) {
  case keeper.arm(timer) {
    Ok(Nil) -> Armed(timer.key)
    Error(reason) -> ArmFailed(timer.key, reason)
  }
}

fn run_due_timer(
  key: key,
  keeper: TimerKeeper(key, problem),
  observed: Timestamp,
) -> TimerUpdate(key, problem) {
  case keeper.fire(key, observed) {
    Ok(outcome) -> Checked(key, outcome)
    Error(reason) -> FireFailed(key, reason)
  }
}
