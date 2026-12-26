//// Coordinate provider turns, atomic budget checks and embedding receipts.
//// The harness selects partition boundaries and owns durable accounting.

import dream_agent/action.{type AttemptId}
import dream_agent/embedder.{
  type Embedder, type Embedding, is_single_request, run_embedder,
}
import dream_agent/error.{type AgentError}
import dream_agent/gate.{
  type Gate, type Turn, handle_embedding_outcome, handle_outcome, require_turn,
}
import dream_agent/provider.{type BudgetEntry, BudgetRefused}
import dream_errors.{type Error}
import gleam/list.{flatten, try_fold, try_map}
import gleam/result.{map, map_error, try}
import gleam/set.{contains, insert, new}

/// One provider request under a stable dispatch identity.
pub type Batch {
  /// Documents occur in the same order as the desired results.
  Batch(id: AttemptId, documents: List(String))
}

/// Return services bound to this attempt, including its usage writer.
pub type Admission(services, budget) {
  /// Each entry records the spending mode applied to that budget.
  Admission(services: services, budgets: List(BudgetEntry(budget)))
}

/// The caller atomically checks all applicable controls and records dispatch.
/// Refuse a duplicate attempt before another send. Bind usage capture to
/// the attempt. Preserve unknown exposure until authoritative settlement.
pub type Accounting(services, budget) {
  /// Settle once even if response validation failed after usage was reported.
  Accounting(
    admit: fn(Batch) -> Result(Admission(services, budget), Error(AgentError)),
    settle: fn(
      AttemptId,
      List(BudgetEntry(budget)),
      Result(List(Embedding), Error(AgentError)),
    ) -> Result(Nil, Error(AgentError)),
  )
}

/// Avoid losing evidence when a request and its finalization both fail.
pub type BatchFailure {
  /// A single provider turn cannot represent multiple wire calls.
  InvalidPartition(id: AttemptId)
  /// Every committed send needs a distinct attempt identity.
  DuplicateAttempt(id: AttemptId)
  /// The allowance owner did not issue a turn.
  GateFailed(id: AttemptId, reason: Error(AgentError))
  /// No request was dispatched. Preserve a failed turn return separately.
  Refused(
    id: AttemptId,
    reason: Error(AgentError),
    returned: Result(Nil, Error(AgentError)),
  )
  /// Each outcome is independent. Recover by ID before any new dispatch.
  Unresolved(
    id: AttemptId,
    response: Result(List(Embedding), Error(AgentError)),
    released: Result(Nil, Error(AgentError)),
    settled: Result(Nil, Error(AgentError)),
  )
  /// The request failed and both finalization operations succeeded.
  RequestFailed(id: AttemptId, reason: Error(AgentError))
}

/// Run caller-partitioned requests in input order. Each batch represents
/// one actual provider call. For Titan provide one batch per input. Keep
/// the same attempt ID through admission, usage capture and settlement.
/// Stop on failure. Previously committed charges remain in the journal.
///
/// ### Admit each embedding batch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/embedding_batches.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/embedder.{type Embedder, type Embedding}
/// import dream_agent/embedding_batch.{
///   type Accounting, type Batch, type BatchFailure, run_batches,
/// }
/// import dream_agent/gate.{type Gate}
///
/// pub fn embed_batches(
///   batches: List(Batch),
///   adapter: Embedder(services),
///   gate: Gate,
///   accounting: Accounting(services, budget),
///   organization: String,
///   now: fn() -> Int,
/// ) -> Result(List(Embedding), BatchFailure) {
///   run_batches(
///     batches,
///     adapter:,
///     gate:,
///     accounting:,
///     organization:,
///     observed_milliseconds: now,
///   )
/// }
/// ```
pub fn run_batches(
  batches: List(Batch),
  adapter adapter: Embedder(services),
  gate gate: Gate,
  accounting accounting: Accounting(services, budget),
  organization organization: String,
  observed_milliseconds now: fn() -> Int,
) -> Result(List(Embedding), BatchFailure) {
  use _ <- try(
    try_fold(batches, new(), fn(seen, batch) {
      validate_batch(seen, batch, adapter)
    }),
  )
  batches
  |> try_map(run_batch(_, adapter, gate, accounting, organization, now))
  |> map(flatten)
}

fn validate_batch(seen, batch: Batch, adapter) {
  case contains(seen, batch.id), is_single_request(adapter, batch.documents) {
    True, _ -> Error(DuplicateAttempt(batch.id))
    False, False -> Error(InvalidPartition(batch.id))
    False, True -> Ok(insert(seen, batch.id))
  }
}

fn run_batch(
  batch: Batch,
  adapter,
  gate,
  accounting: Accounting(services, budget),
  organization,
  now,
) {
  use turn <- try(
    require_turn(batch.id, gate, organization:)
    |> map_error(GateFailed(batch.id, _)),
  )
  case accounting.admit(batch) {
    Error(reason) ->
      Error(Refused(
        batch.id,
        reason,
        handle_outcome(
          turn,
          BudgetRefused(reason),
          observed_milliseconds: now(),
        ),
      ))
    Ok(grant) -> dispatch_batch(batch, adapter, turn, accounting, grant, now)
  }
}

fn dispatch_batch(
  batch: Batch,
  adapter,
  turn: Turn,
  accounting: Accounting(services, budget),
  grant: Admission(services, budget),
  now,
) {
  let result = run_embedder(adapter, batch.documents, services: grant.services)
  let released = handle_embedding_outcome(turn, result, now())
  let settled = accounting.settle(batch.id, grant.budgets, result)
  case released, settled {
    Ok(Nil), Ok(Nil) -> result |> map_error(RequestFailed(batch.id, _))
    _, _ -> Error(Unresolved(batch.id, result, released, settled))
  }
}
