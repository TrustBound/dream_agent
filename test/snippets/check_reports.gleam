import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{type BranchReport, type Workflow, run_agent_reports}
import dream_errors.{type Error}

pub fn check_reports(
  flow: Workflow(services),
  agents: List(
    #(AgentBinding(services, input, output), Definition(input, output)),
  ),
  draft: input,
) -> Result(List(BranchReport(output)), Error(AgentError)) {
  run_agent_reports(flow, key: "checks", agents:, input: draft)
}
