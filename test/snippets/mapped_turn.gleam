import dream_agent/agent.{type Agent}
import dream_agent/turn.{type State, create_mapped_state}
import gleam/int.{to_string}

pub fn mapped_turn(
  agent: Agent(services, Int, Int),
  value: Int,
  reference reference: String,
) -> State(services, String) {
  create_mapped_state(agent, input: value, reference:, transform: to_string)
}
