import dream_agent/config.{create_agent_capacity, create_positive_depth}
import dream_agent/limit.{type AgentCapacity, type TreeDepth, MaxDepth}

pub fn capacity(value: Int) -> AgentCapacity {
  let assert Ok(checked) = create_agent_capacity(value)
  checked
}

pub fn depth(levels: Int) -> TreeDepth {
  let assert Ok(value) = create_positive_depth(levels)
  MaxDepth(value)
}
