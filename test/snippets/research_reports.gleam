import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{
  type BranchReport, type Workflow, run_parallel_reports,
}
import dream_errors.{type Error}

pub fn research_reports(
  flow: Workflow(services),
  researcher: AgentBinding(services, input, output),
  definition: Definition(input, output),
  questions: List(input),
) -> Result(List(BranchReport(output)), Error(AgentError)) {
  run_parallel_reports(
    flow,
    key: "research",
    agent: researcher,
    definition:,
    inputs: questions,
  )
}
