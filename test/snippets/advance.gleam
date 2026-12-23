import dream_agent/error.{type AgentError}
import dream_agent/turn.{
  type Plan, type Reply, type State, apply_reply, get_plan,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn advance(
  current: State(services, output),
  reply: Reply,
) -> Result(Plan(output), Error(AgentError)) {
  use next <- try(apply_reply(current, reply))
  get_plan(next)
}
