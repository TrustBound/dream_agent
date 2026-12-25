//// Exercise the trusted adapter against the isolated PostgreSQL fixture.

import dream_agent/wakeup.{
  type ClaimOutcome, type CommitFailure, ClaimMissed, ClaimStore,
  ClaimUnconfirmed, Claimed, CommitUnknown, HistoricalClaim, NoCapacity,
}
import gleam/io.{println}
import gleam/option.{type Option, None, Some}
import snippets/claim_history.{claim_history}
import snippets/claim_work.{claim_work}

pub fn main() -> Nil {
  case exchange("target") {
    "recover" -> recover()
    target -> claim(target)
  }
}

fn recover() -> Nil {
  let slot = exchange("reservation")
  let assert Ok(HistoricalClaim(held, generation, "lost")) =
    claim_history(ClaimUnconfirmed(slot, "lost"), lookup)
  println("recorded " <> held <> " " <> generation)
}

fn lookup(slot: String) -> Result(Option(#(String, String)), String) {
  let actual = exchange("lookup " <> slot)
  let generation = exchange("generation")
  Ok(Some(#(actual, generation)))
}

fn claim(target: String) -> Nil {
  let store = ClaimStore(reserve, commit, release)
  case claim_work(target, store) {
    Ok(result) -> print_claim(result)
    Error(problem) -> {
      let assert ClaimUnconfirmed(slot, "lost") = problem
      println("unconfirmed " <> slot)
    }
  }
}

fn print_claim(result: ClaimOutcome(String, String)) -> Nil {
  case result {
    NoCapacity -> println("full")
    ClaimMissed -> println("miss")
    Claimed(slot, generation) -> println("held " <> slot <> " " <> generation)
  }
}

fn reserve(trigger: String) -> Result(Option(String), String) {
  case exchange("reserve " <> trigger) {
    "full" -> Ok(None)
    slot -> Ok(Some(slot))
  }
}

fn commit(
  trigger: String,
  slot: String,
) -> Result(Option(String), CommitFailure(String)) {
  case exchange("claim " <> trigger <> " " <> slot) {
    "miss" -> Ok(None)
    "lost" -> Error(CommitUnknown("lost"))
    generation -> Ok(Some(generation))
  }
}

fn release(slot: String) -> Result(Nil, String) {
  let assert "released" = exchange("release " <> slot)
  Ok(Nil)
}

@external(erlang, "dream_agent_model_step_fixture", "exchange")
fn exchange(command: String) -> String
