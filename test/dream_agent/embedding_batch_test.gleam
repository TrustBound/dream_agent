import dream_agent/action.{type AttemptId, AttemptId}
import dream_agent/embedder.{Embedding, IndexedEmbedding, create_embedder}
import dream_agent/embedding_batch.{
  type Batch, Accounting, Admission, Batch, DuplicateAttempt, InvalidPartition,
  Refused, RequestFailed, Unresolved,
}
import dream_agent/error.{AgentError, agent_error_to_dream_error}
import dream_agent/failure.{RateLimited}
import dream_agent/gate.{
  Granted, PauseUntil, ProviderKey, TurnRequested, TurnReturned,
}
import dream_agent/limit.{Reservation}
import dream_agent/outcome.{BudgetNotSet, ProviderFailed}
import dream_agent/provider.{BudgetEntry}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil}
import gleam/erlang/process.{new_subject, receive_forever, send, spawn_unlinked}
import gleam/option.{None, Some}
import snippets/close_directory.{close_directory}
import snippets/embedding_batches.{embed_batches}
import snippets/offer_turn.{offer_turn}
import snippets/titan_vectors.{vectors}
import snippets/turn_directory.{turn_directory}

type Event {
  Checked(AttemptId)
  Sent(AttemptId)
  Charged(AttemptId)
}

pub fn tests() -> TestSuite {
  describe("Embedding batch gate", [
    it("settle the first batch and refuse the second before sending", fn() {
      // Arrange
      let events = new_subject()
      let first = Batch(AttemptId(nil), ["a"])
      let second = Batch(AttemptId(max), ["private"])
      let ledger =
        Accounting(
          fn(batch: Batch) {
            send(events, Checked(batch.id))
            case batch.id == first.id {
              True -> admit(batch)
              False -> refuse(batch)
            }
          },
          fn(id, _, _) {
            send(events, Charged(id))
            Ok(Nil)
          },
        )
      // Act
      let #(actual, signals) =
        run([first, second], ledger, fn(id, documents) {
          send(events, Sent(id))
          provide(id, documents)
        })
      // Assert
      #(
        actual,
        receive_forever(signals),
        receive_forever(events),
        receive_forever(events),
        receive_forever(events),
        receive_forever(events),
      )
      |> should
      |> be_equal(#(
        Error(Refused(second.id, problem(BudgetNotSet), Ok(Nil))),
        TurnReturned(ProviderKey(nil), second.id),
        Checked(first.id),
        Sent(first.id),
        Charged(first.id),
        Checked(second.id),
      ))
      |> or_fail_with(
        "Expected admission, send and settlement followed by a new check",
      )
    }),
    it("reject invalid partitions before requesting a provider turn", fn() {
      // Arrange
      let key = ProviderKey(nil)
      let #(gates, loaded) = turn_directory([key], key, new_subject())
      let assert Ok(gate) = loaded
      close_directory(gates)
      let assert Some(adapter) = vectors(2, True)
      let ledger = Accounting(refuse, unexpected)
      let batch = Batch(AttemptId(nil), ["text"])
      let invalid = Batch(AttemptId(max), ["a", "b"])
      // Act
      let duplicate =
        embed_batches([batch, batch], adapter, gate, ledger, "red", now)
      let multiple =
        embed_batches([batch, invalid], adapter, gate, ledger, "red", now)
      // Assert
      #(duplicate, multiple)
      |> should
      |> be_equal(#(
        Error(DuplicateAttempt(batch.id)),
        Error(InvalidPartition(invalid.id)),
      ))
      |> or_fail_with("Expected a distinct attempt for each Titan request")
    }),
    it("apply admission and charge each batch under its own attempt", fn() {
      // Arrange
      let events = new_subject()
      let first = Batch(AttemptId(nil), ["a", "b"])
      let second = Batch(AttemptId(max), ["a"])
      let ledger =
        Accounting(admit, fn(id, budgets, _) {
          send(events, #(id, budgets))
          Ok(Nil)
        })
      // Act
      let #(actual, _) = run([first, second], ledger, provide)
      // Assert
      #(actual, receive_forever(events), receive_forever(events))
      |> should
      |> be_equal(#(
        Ok([Embedding([1.0]), Embedding([2.0]), Embedding([3.0])]),
        #(first.id, [BudgetEntry(first.id, Reservation)]),
        #(second.id, [BudgetEntry(second.id, Reservation)]),
      ))
      |> or_fail_with("Expected per-attempt settlement and ordered vectors")
    }),
    it("return an unused turn without sending a refused request", fn() {
      // Arrange
      let batch = Batch(AttemptId(nil), ["private"])
      let ledger = Accounting(refuse, unexpected)
      // Act
      let #(actual, signals) = run([batch], ledger, blocked)
      // Assert
      #(actual, receive_forever(signals))
      |> should
      |> be_equal(#(
        Error(Refused(batch.id, problem(BudgetNotSet), Ok(Nil))),
        TurnReturned(ProviderKey(nil), batch.id),
      ))
      |> or_fail_with("Expected a returned turn")
    }),
    it("settle the provider failure and inform the gate", fn() {
      // Arrange
      let batch = Batch(AttemptId(nil), ["text"])
      let ledger = Accounting(admit, save)
      // Act
      let #(actual, signals) = run([batch], ledger, limited)
      // Assert
      #(actual, receive_forever(signals))
      |> should
      |> be_equal(#(
        Error(RequestFailed(batch.id, limited_error())),
        PauseUntil(ProviderKey(nil), 17),
      ))
      |> or_fail_with("Expected a pause and preserved failure")
    }),
    it("preserve evidence on a lost settlement", fn() {
      // Arrange
      let batch = Batch(AttemptId(nil), ["a"])
      let ledger = Accounting(admit, lost)
      // Act
      let #(actual, _) = run([batch], ledger, provide)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Unresolved(
          batch.id,
          Ok([Embedding([3.0])]),
          Ok(Nil),
          Error(problem(BudgetNotSet)),
        )),
      )
      |> or_fail_with("Expected the response and failed settlement together")
    }),
  ])
}

fn run(batches, ledger, call) {
  let signals = new_subject()
  let key = ProviderKey(nil)
  let #(gates, loaded) = turn_directory([key], key, signals)
  let assert Ok(gate) = loaded
  let assert Some(adapter) = create_embedder(call, dimensions: 1)
  let result = new_subject()
  let _ =
    spawn_unlinked(fn() {
      send(result, embed_batches(batches, adapter, gate, ledger, "red", now))
    })
  grant(batches, signals, gate)
  let value = receive_forever(result)
  close_directory(gates)
  #(value, signals)
}

fn grant(batches: List(Batch), signals, gate) {
  case batches {
    [] -> Nil
    [first, ..rest] -> {
      let assert TurnRequested(_, id) = receive_forever(signals)
      let assert True = id == first.id
      let assert Ok(Granted(_)) = offer_turn(gate, now())
      grant(rest, signals, gate)
    }
  }
}

fn now() {
  10
}

fn admit(batch: Batch) {
  Ok(Admission(batch.id, [BudgetEntry(batch.id, Reservation)]))
}

fn save(_, _, _) {
  Ok(Nil)
}

fn lost(_, _, _) {
  Error(problem(BudgetNotSet))
}

fn refuse(_) {
  Error(problem(BudgetNotSet))
}

fn unexpected(_, _, _) {
  panic as "settled a refusal"
}

fn blocked(_, _) {
  panic as "sent a refusal"
}

fn limited(_, _) {
  Error(limited_error())
}

fn limited_error() {
  problem(ProviderFailed("embedding", RateLimited(Some(7))))
}

fn problem(reason) {
  agent_error_to_dream_error(AgentError(None, None, reason))
}

fn provide(_, documents) {
  case documents {
    ["a", "b"] ->
      Ok([
        IndexedEmbedding(1, Embedding([2.0])),
        IndexedEmbedding(0, Embedding([1.0])),
      ])
    _ -> Ok([IndexedEmbedding(0, Embedding([3.0]))])
  }
}
