import dream_access.{type AgentRef}
import dream_agent/agent.{type AgentBinding, create_binding}
import dream_agent/config.{type Definition, type StoredInput}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{type Workflow, run_workflow, workflow}
import dream_errors.{type Error}

pub fn run_report(
  flow: Workflow(services),
  input: StoredInput,
  binding: AgentBinding(services, String, String),
  definition: Definition(String, String),
) -> Result(String, Error(AgentError)) {
  run_workflow(flow, input:, agent: binding, definition:, run: report)
}

pub fn register_report(
  reference: AgentRef,
) -> AgentBinding(services, String, String) {
  workflow(name: "report", run: report)
  |> create_binding(reference:)
}

fn report(_flow: Workflow(services), topic: String) {
  Ok("Report for " <> topic)
}
