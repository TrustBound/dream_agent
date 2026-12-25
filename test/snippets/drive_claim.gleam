import dream_agent/outcome.{type Driver}
import dream_agent/wakeup.{
  type ClaimStore, type DispatchFailure, type DispatchOutcome, run_ready_work,
}

pub fn drive_claim(
  target: target,
  store: ClaimStore(target, slot, #(Driver, claim), problem),
  start: fn(slot, claim) -> Result(Nil, problem),
) -> Result(DispatchOutcome(slot, claim), DispatchFailure(slot, claim, problem)) {
  run_ready_work(target, store, start:)
}
