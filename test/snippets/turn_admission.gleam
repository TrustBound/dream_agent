import dream_agent/error.{type AgentError}
import dream_agent/gate.{type Gate, type Turn, handle_outcome, require_turn}
import dream_agent/provider.{
  type Admission, type BudgetEntry, type ModelAttempt, Admission,
}
import dream_errors.{type Error}

pub fn turn_admission(
  gate: Gate,
  organization: String,
  now: fn() -> Int,
  admit: fn(ModelAttempt, Turn) ->
    Result(List(BudgetEntry(budget)), Error(AgentError)),
) -> Admission(Turn, budget) {
  Admission(
    enter: fn(attempt) {
      require_turn(attempt.id, gate, organization: organization)
    },
    admit: admit,
    finish: fn(_attempt, turn, outcome) {
      handle_outcome(turn, outcome, observed_milliseconds: now())
    },
  )
}
