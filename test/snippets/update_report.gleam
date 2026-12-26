import dream_access.{type AgentRef}
import dream_agent/agent.{type Agent}
import dream_agent/application.{type Application, update}

pub fn update_report(
  writer: Agent(services, String, Int),
  operation: Application(#(String, Int), String),
  reference: AgentRef,
) -> Agent(services, String, String) {
  writer |> update(with: operation, reference:)
}
