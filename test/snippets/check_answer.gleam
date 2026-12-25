import dream_agent/error.{type AgentError}
import dream_agent/failure.{type SchemaFault}
import dream_agent/turn.{
  type CheckedStep, type Plan, type Reply, type State, apply_checked_reply,
  create_checked_turn, get_checked_plan,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn check_answer(
  state: State(services, output),
  corrections: Int,
  feedback: fn(SchemaFault) -> Result(String, Error(AgentError)),
  answer: fn(Plan(output)) -> Reply,
) -> Result(CheckedStep(services, output), Error(AgentError)) {
  use turn <- try(create_checked_turn(state, corrections:, feedback:))
  use plan <- try(get_checked_plan(turn))
  apply_checked_reply(turn, answer(plan))
}
