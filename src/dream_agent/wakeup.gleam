//// Discover durable wake-ups after a committed PostgreSQL subscription.
//// The harness owns connection lifetime, transaction scopes and work claims.
//// A signal never names an authorized target or grants permission to run.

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

const channel = "dream_agent_wakeups"

const discovery =
  "SELECT organization, trigger_id, target_id, root_run_id, cause, disposition, claimed_generation, accepted_at FROM agent_ready_wakeups()"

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

fn load_work(
  listener: Listener(work, problem),
) -> Result(work, ListenerFailure(problem)) {
  listener.discover(discovery) |> map_error(DiscoveryFailed)
}
