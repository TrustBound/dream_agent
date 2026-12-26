import dream_agent/config.{type Branch}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{
  type FeedbackJournal, type Revision, type RevisionResult, type Workflow,
  create_revision_stage, run_revision_stage,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn review_drafts(
  flow: Workflow(services),
  original: Revision(draft),
  writer: Branch(services, verdict, draft),
  reviewer: Branch(services, draft, verdict),
  accepted: fn(verdict) -> Bool,
  rounds: Int,
  journal: FeedbackJournal(draft, verdict),
) -> Result(RevisionResult(draft, verdict), Error(AgentError)) {
  use stage <- try(create_revision_stage(writer, reviewer:, accepted:, rounds:))
  run_revision_stage(
    flow,
    stage,
    original:,
    writer_key: "writer",
    review_key: "review",
    journal:,
  )
}
