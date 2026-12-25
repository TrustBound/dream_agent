import dream_agent/agent.{type AgentBinding}
import dream_agent/config.{type Definition}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{
  type ReviewRound, type Workflow, type Writer, run_review_step,
}
import dream_errors.{type Error}

pub fn review_round(
  flow: Workflow(services),
  reviewer: AgentBinding(services, draft, verdict),
  definition: Definition(draft, verdict),
  writer: Writer,
  draft: draft,
  accepted: fn(verdict) -> Bool,
) -> Result(ReviewRound(draft, verdict), Error(AgentError)) {
  run_review_step(
    flow,
    key: "review/round-1",
    reviewer: reviewer,
    definition: definition,
    writer: writer,
    draft: draft,
    accepted: accepted,
  )
}
