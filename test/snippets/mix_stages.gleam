import dream_agent/agent.{type Agent, type AgentBinding, agent}
import dream_agent/config.{type Definition, add_stage}
import dream_agent/workflow.{add_map_stage}

pub fn summarize(
  read: AgentBinding(services, String, Int),
  reading: Definition(String, Int),
  write: AgentBinding(services, List(Int), String),
  report: Definition(List(Int), String),
) -> Agent(services, List(String), String) {
  agent(name: "summary")
  |> add_map_stage(read, definition: reading)
  |> add_stage(write, definition: report)
}
