import dream_agent/agent.{type Agent, type AgentBinding, agent}
import dream_agent/config.{type Definition, add_stage}

pub fn typed_stages(
  count: AgentBinding(services, String, Int),
  measure: Definition(String, Int),
  describe: AgentBinding(services, Int, String),
  report: Definition(Int, String),
) -> Agent(services, String, String) {
  agent(name: "summary")
  |> add_stage(count, definition: measure)
  |> add_stage(describe, definition: report)
}
