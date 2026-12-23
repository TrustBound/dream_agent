import dream_agent/error.{type AgentError}
import dream_agent/gate.{type Allocation, type Gate, apply_capacity}
import dream_errors.{type Error}

pub fn offer_turn(
  gate: Gate,
  now: Int,
) -> Result(Allocation, Error(AgentError)) {
  apply_capacity(gate, now_milliseconds: now)
}
