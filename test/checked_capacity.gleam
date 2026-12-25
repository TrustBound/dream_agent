import dream_agent/config.{create_agent_capacity}
import dream_agent/limit.{type AgentCapacity}

pub fn capacity(value: Int) -> AgentCapacity {
  let assert Ok(checked) = create_agent_capacity(value)
  checked
}
