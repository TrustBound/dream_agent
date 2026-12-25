//// Discover durable wake-ups after a committed PostgreSQL subscription.
//// The harness owns connection lifetime, transaction scopes and work claims.
//// A signal never names an authorized target or grants permission to run.

import dream_agent/outcome.{type Driver, Automatic, Manual}
import gleam/option.{type Option, None, Some}
import gleam/result.{map, map_error, try}

/// Wake-up hints are independent of business triggers and feed positions.
pub type Signal {
  /// The channel from a PostgreSQL notification. Never trust the payload.
  Notification(channel: String)
  /// Work may be eligible after a capacity change or its registration.
  CapacityAvailable
  /// Another owner released its run tree.
  OwnershipReleased
  /// A lease expiry may have left work for a new owner.
  OwnershipExpired
}

/// Keep adapter failures distinct and preserve the original reason.
pub type ListenerFailure(problem) {
  /// The session could not commit its LISTEN subscription.
  SubscriptionFailed(reason: problem)
  /// Reading the committed queue failed.
  DiscoveryFailed(reason: problem)
}

/// Use only for the lifetime of the subscribed connection.
pub opaque type Listener(work, problem) {
  /// The callback opens a fresh authorized snapshot for each query.
  Listener(discover: fn(String) -> Result(work, problem))
}

/// The trusted adapter binds an exclusive capacity reservation to a target.
/// Keep the reservation discoverable across process loss. Check authority,
/// eligibility and the tree generation inside the claim transaction.
pub type ClaimStore(target, slot, claim, problem) {
  /// Reserve returns None when full. Commit returns None only for a known
  /// miss. Release must identify the original reservation even after recovery.
  ClaimStore(
    reserve: fn(target) -> Result(Option(slot), problem),
    commit: fn(target, slot) -> Result(Option(claim), CommitFailure(problem)),
    release: fn(slot) -> Result(Nil, problem),
  )
}

/// Preserve the distinction between rollback and a lost acknowledgement.
pub type CommitFailure(problem) {
  /// The adapter established that no claim committed.
  RolledBack(reason: problem)
  /// The adapter cannot establish the outcome. Reconcile before reuse.
  CommitUnknown(reason: problem)
}

/// A claim does not advance a run or change its wait policy.
pub type ClaimOutcome(slot, claim) {
  /// Leave the target discoverable until capacity is available.
  NoCapacity
  /// No eligible row was claimed and the reservation was returned.
  ClaimMissed
  /// The worker takes over the reservation and the committed ownership proof.
  Claimed(reservation: slot, receipt: claim)
}

/// Preserve private recovery evidence for the trusted driver.
pub type ClaimFailure(slot, problem) {
  /// No reservation was returned by the capacity adapter.
  ReservationFailed(reason: problem)
  /// No claim committed and the unused reservation was returned.
  ClaimRejected(reason: problem)
  /// Recover the transaction outcome before dispatch or release.
  ClaimUnconfirmed(reservation: slot, reason: problem)
  /// A failed receipt read leaves the original commit unresolved.
  ReceiptLookupFailed(reservation: slot, reason: problem, original: problem)
  /// The returned receipt belongs to another reservation. Withhold it.
  ReceiptMismatch(reservation: slot, reason: problem)
  /// Reconcile the release. Keep the original rollback reason if present.
  ReleaseFailed(reservation: slot, reason: problem, rollback: Option(problem))
}

/// Evidence of a past claim. Never use it as current authority to dispatch.
pub type HistoricalClaim(slot, receipt, problem) {
  /// Keep the original acknowledgement error alongside the recovered record.
  HistoricalClaim(reservation: slot, receipt: receipt, original: problem)
}

/// After admission, only an automatic driver can receive a start callback.
pub type DispatchOutcome(slot, claim) {
  /// Capacity is unavailable. Leave the target queued.
  AwaitingCapacity
  /// No work was claimed and the slot was returned.
  WorkUnavailable
  /// Return the reservation to the explicit driver without advancing it.
  ManualClaim(reservation: slot, receipt: claim)
  /// The automatic worker accepted responsibility for the claimed slot.
  WorkerStarted(reservation: slot, receipt: claim)
}

/// Preserve enough evidence to reconcile either transaction independently.
pub type DispatchFailure(slot, claim, problem) {
  /// No start was attempted. Reconcile the admission as indicated.
  AdmissionFailed(reason: ClaimFailure(slot, problem))
  /// Keep the reservation until the trusted driver confirms startup state.
  StartUnconfirmed(reservation: slot, receipt: claim, reason: problem)
}

const channel = "dream_agent_wakeups"

const discovery =
  "SELECT organization, trigger_id, target_id, root_run_id, cause, disposition, claimed_generation, accepted_at FROM agent_ready_wakeups() UNION ALL SELECT w.organization, w.trigger_id, w.target_id, w.root_run_id, w.cause, w.disposition, w.claimed_generation, w.accepted_at FROM agent_wakeups w JOIN agent_run_trees t ON (t.organization,t.root_run_id)=(w.organization,w.root_run_id) WHERE w.disposition='claimed' AND (w.claimed_generation<t.generation OR (w.claimed_generation=t.generation AND (t.owner IS NULL OR t.lease_until<=statement_timestamp())))"

/// At startup and after every reconnect, commit LISTEN on the supplied
/// channel before discovery. Retain notifications received during discovery.
/// The caller owns cleanup on either failure. Do not reuse a lost connection.
///
/// ### Discover work after a committed subscription <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/wakeup_listener.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/wakeup.{
///   type Listener, type ListenerFailure, type Signal, handle_signal,
///   start_listener,
/// }
/// import gleam/option.{type Option}
///
/// pub fn connect(
///   listen: fn(String) -> Result(Nil, problem),
///   discover: fn(String) -> Result(work, problem),
/// ) -> Result(#(Listener(work, problem), work), ListenerFailure(problem)) {
///   start_listener(listen:, discover:)
/// }
///
/// pub fn revisit(
///   listener: Listener(work, problem),
///   signal: Signal,
/// ) -> Result(Option(work), ListenerFailure(problem)) {
///   handle_signal(listener, signal)
/// }
/// ```
pub fn start_listener(
  listen listen: fn(String) -> Result(Nil, problem),
  discover discover: fn(String) -> Result(work, problem),
) -> Result(#(Listener(work, problem), work), ListenerFailure(problem)) {
  use Nil <- try(listen(channel) |> map_error(SubscriptionFailed))
  let listener = Listener(discover)
  use ready <- try(load_work(listener))
  Ok(#(listener, ready))
}

/// Return None for an unrelated channel. A relevant hint always reads fresh
/// state, even on duplicate delivery. The result is never a claim or a start.
///
/// ### Discover work after a committed subscription <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/wakeup_listener.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/wakeup.{
///   type Listener, type ListenerFailure, type Signal, handle_signal,
///   start_listener,
/// }
/// import gleam/option.{type Option}
///
/// pub fn connect(
///   listen: fn(String) -> Result(Nil, problem),
///   discover: fn(String) -> Result(work, problem),
/// ) -> Result(#(Listener(work, problem), work), ListenerFailure(problem)) {
///   start_listener(listen:, discover:)
/// }
///
/// pub fn revisit(
///   listener: Listener(work, problem),
///   signal: Signal,
/// ) -> Result(Option(work), ListenerFailure(problem)) {
///   handle_signal(listener, signal)
/// }
/// ```
pub fn handle_signal(
  listener: Listener(work, problem),
  signal: Signal,
) -> Result(Option(work), ListenerFailure(problem)) {
  case signal {
    Notification(name) if name != channel -> Ok(None)
    Notification(_)
    | CapacityAvailable
    | OwnershipReleased
    | OwnershipExpired -> map(load_work(listener), Some)
  }
}

/// Reserve capacity before claiming an eligible target. Return unused
/// capacity on a confirmed miss or rollback. Transfer a committed reservation
/// to the driver and leave uncertain outcomes for explicit reconciliation.
///
/// ### Reserve capacity for a durable work claim <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/claim_work.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/wakeup.{
///   type ClaimFailure, type ClaimOutcome, type ClaimStore, run_claim,
/// }
///
/// pub fn claim_work(
///   target: target,
///   store: ClaimStore(target, slot, claim, problem),
/// ) -> Result(ClaimOutcome(slot, claim), ClaimFailure(slot, problem)) {
///   run_claim(target, store)
/// }
/// ```
pub fn run_claim(
  target: target,
  store: ClaimStore(target, slot, claim, problem),
) -> Result(ClaimOutcome(slot, claim), ClaimFailure(slot, problem)) {
  use reserved <- try(store.reserve(target) |> map_error(ReservationFailed))
  case reserved {
    None -> Ok(NoCapacity)
    Some(slot) -> handle_claim(store.commit(target, slot), slot, store.release)
  }
}

/// Inspect an unconfirmed claim without reserving, releasing or dispatching.
/// The trusted reader must use the original admission in a fresh authorized
/// snapshot. Return the reservation from the stored row with its receipt.
/// A miss preserves the uncertainty. Other failures pass through unchanged.
///
/// ### Recover a claim from its original reservation <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/claim_history.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/wakeup.{
///   type ClaimFailure, type HistoricalClaim, load_claim_receipt,
/// }
/// import gleam/option.{type Option}
///
/// pub fn claim_history(
///   failure: ClaimFailure(slot, problem),
///   lookup: fn(slot) -> Result(Option(#(slot, receipt)), problem),
/// ) -> Result(
///   HistoricalClaim(slot, receipt, problem),
///   ClaimFailure(slot, problem),
/// ) {
///   load_claim_receipt(failure, using: lookup)
/// }
/// ```
pub fn load_claim_receipt(
  failure: ClaimFailure(slot, problem),
  using lookup: fn(slot) -> Result(Option(#(slot, receipt)), problem),
) -> Result(
  HistoricalClaim(slot, receipt, problem),
  ClaimFailure(slot, problem),
) {
  case failure {
    ClaimUnconfirmed(slot, original) ->
      validate_receipt(lookup(slot), slot, original)
    _ -> Error(failure)
  }
}

/// Reserve and commit through the supplied store. Read the persisted driver
/// with the claim. The start callback must recheck authority, capacity and
/// current ownership before dispatch. Return a manual claim to its caller.
///
/// ### Dispatch according to the persisted driver <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/drive_claim.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/outcome.{type Driver}
/// import dream_agent/wakeup.{
///   type ClaimStore, type DispatchFailure, type DispatchOutcome, run_ready_work,
/// }
///
/// pub fn drive_claim(
///   target: target,
///   store: ClaimStore(target, slot, #(Driver, claim), problem),
///   start: fn(slot, claim) -> Result(Nil, problem),
/// ) -> Result(DispatchOutcome(slot, claim), DispatchFailure(slot, claim, problem)) {
///   run_ready_work(target, store, start:)
/// }
/// ```
pub fn run_ready_work(
  target: target,
  store: ClaimStore(target, slot, #(Driver, claim), problem),
  start start: fn(slot, claim) -> Result(Nil, problem),
) -> Result(DispatchOutcome(slot, claim), DispatchFailure(slot, claim, problem)) {
  use outcome <- try(run_claim(target, store) |> map_error(AdmissionFailed))
  handle_dispatch(outcome, start)
}

fn handle_dispatch(
  outcome: ClaimOutcome(slot, #(Driver, claim)),
  start: fn(slot, claim) -> Result(Nil, problem),
) -> Result(DispatchOutcome(slot, claim), DispatchFailure(slot, claim, problem)) {
  case outcome {
    NoCapacity -> Ok(AwaitingCapacity)
    ClaimMissed -> Ok(WorkUnavailable)
    Claimed(slot, #(Manual, receipt)) -> Ok(ManualClaim(slot, receipt))
    Claimed(slot, #(Automatic, receipt)) -> start_worker(slot, receipt, start)
  }
}

fn start_worker(
  slot: slot,
  receipt: claim,
  start: fn(slot, claim) -> Result(Nil, problem),
) -> Result(DispatchOutcome(slot, claim), DispatchFailure(slot, claim, problem)) {
  case start(slot, receipt) {
    Ok(Nil) -> Ok(WorkerStarted(slot, receipt))
    Error(reason) -> Error(StartUnconfirmed(slot, receipt, reason))
  }
}

fn validate_receipt(
  found: Result(Option(#(slot, receipt)), problem),
  slot: slot,
  original: problem,
) -> Result(
  HistoricalClaim(slot, receipt, problem),
  ClaimFailure(slot, problem),
) {
  case found {
    Ok(Some(#(actual, receipt))) if actual == slot ->
      Ok(HistoricalClaim(slot, receipt, original))
    Ok(Some(_)) -> Error(ReceiptMismatch(slot, original))
    Ok(None) -> Error(ClaimUnconfirmed(slot, original))
    Error(reason) -> Error(ReceiptLookupFailed(slot, reason, original))
  }
}

fn load_work(
  listener: Listener(work, problem),
) -> Result(work, ListenerFailure(problem)) {
  listener.discover(discovery) |> map_error(DiscoveryFailed)
}

fn handle_claim(
  result: Result(Option(claim), CommitFailure(problem)),
  slot: slot,
  release: fn(slot) -> Result(Nil, problem),
) -> Result(ClaimOutcome(slot, claim), ClaimFailure(slot, problem)) {
  case result {
    Ok(Some(receipt)) -> Ok(Claimed(slot, receipt))
    Ok(None) -> handle_release(release(slot), slot, None)
    Error(RolledBack(reason)) ->
      handle_release(release(slot), slot, Some(reason))
    Error(CommitUnknown(reason)) -> Error(ClaimUnconfirmed(slot, reason))
  }
}

fn handle_release(
  result: Result(Nil, problem),
  slot: slot,
  rollback: Option(problem),
) -> Result(ClaimOutcome(slot, claim), ClaimFailure(slot, problem)) {
  case result, rollback {
    Error(reason), _ -> Error(ReleaseFailed(slot, reason, rollback))
    Ok(Nil), None -> Ok(ClaimMissed)
    Ok(Nil), Some(reason) -> Error(ClaimRejected(reason))
  }
}
