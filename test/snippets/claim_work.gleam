import dream_agent/wakeup.{
  type ClaimFailure, type ClaimOutcome, type ClaimStore, run_claim,
}

pub fn claim_work(
  target: target,
  store: ClaimStore(target, slot, claim, problem),
) -> Result(ClaimOutcome(slot, claim), ClaimFailure(slot, problem)) {
  run_claim(target, store)
}
