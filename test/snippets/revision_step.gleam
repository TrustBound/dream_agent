import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{
  type ReviewRecord, type Revision, type Workflow, run_revision_step,
}
import dream_errors.{type Error}

pub fn revision_step(
  flow: Workflow(services),
  writer: AgentBinding(services, verdict, draft),
  definition: Definition(verdict, draft),
  review: ReviewRecord(draft, verdict),
) -> Result(Revision(draft), Error(AgentError)) {
  run_revision_step(flow, key: "writer/round-2", writer:, definition:, review:)
}
