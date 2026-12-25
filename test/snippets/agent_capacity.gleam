import dream_agent/limit.{type Shape, get_agent_capacity}

pub fn get_slots(shape: Shape) -> Int {
  get_agent_capacity(shape.concurrent_agents)
}
