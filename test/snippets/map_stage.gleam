import dream_agent/agent.{type Agent, type AgentBinding, agent}
import dream_agent/config.{type Definition}
import dream_agent/workflow.{add_map_stage}

pub fn check_items(
  worker: AgentBinding(services, item, checked),
  codec: Definition(item, checked),
) -> Agent(services, List(item), List(checked)) {
  agent(name: "checks") |> add_map_stage(worker, definition: codec)
}
