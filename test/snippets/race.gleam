import dream_agent/error.{type AgentError}
import dream_agent/hedge.{
  type Candidate, type HedgeControl, type HedgeResult, run_hedge,
}
import dream_errors.{type Error}

pub fn race(
  primary: Candidate(turn, budget),
  secondary: Candidate(turn, budget),
  control: HedgeControl,
) -> Result(HedgeResult(budget), Error(AgentError)) {
  run_hedge(primary, secondary, control:)
}
