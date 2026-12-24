import dream_access.{type AgentRef}
import dream_agent/turn.{type State, get_stage_agent}
import gleam/option.{type Option}

pub fn stage_reference(state: State(services, output)) -> Option(AgentRef) {
  get_stage_agent(state)
}
