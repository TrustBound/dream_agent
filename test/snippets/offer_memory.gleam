import dream_agent/agent.{type Agent, add_memory}
import dream_agent/memory.{type Memory}

pub fn offer_memory(
  agent: Agent(services, input, output),
  collection: Memory(services, item),
) -> Agent(services, input, output) {
  agent |> add_memory(collection)
}
