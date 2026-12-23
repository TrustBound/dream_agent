import dream_agent/config.{
  type Registry, type StoredInput, type StoredOutput, restore_state,
}
import dream_agent/error.{type AgentError}
import dream_agent/turn.{type State}
import dream_errors.{type Error}

pub fn recover_turn(
  input: StoredInput,
  registry: Registry(services),
  reference reference: String,
) -> Result(State(services, StoredOutput), Error(AgentError)) {
  restore_state(input, registry, reference:)
}
