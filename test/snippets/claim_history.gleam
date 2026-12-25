import dream_agent/wakeup.{
  type ClaimFailure, type HistoricalClaim, load_claim_receipt,
}
import gleam/option.{type Option}

pub fn claim_history(
  failure: ClaimFailure(slot, problem),
  lookup: fn(slot) -> Result(Option(#(slot, receipt)), problem),
) -> Result(
  HistoricalClaim(slot, receipt, problem),
  ClaimFailure(slot, problem),
) {
  load_claim_receipt(failure, using: lookup)
}
