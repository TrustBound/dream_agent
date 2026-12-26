import dream_access.{type Matcher}
import dream_agent/error.{type AgentError}
import dream_agent/workflow.{
  type ReviewJournal, type ReviewResolution, type RevisionResult,
  type RevisionStage, type StepResult, type Workflow, run_review_decision,
}
import dream_errors.{type Error}

pub fn decide_draft(
  flow: Workflow(services),
  stage: RevisionStage(services, draft, verdict),
  boundary: RevisionResult(draft, verdict),
  reviewer: Matcher,
  journal: ReviewJournal(draft, verdict),
) -> Result(StepResult(ReviewResolution(draft, verdict)), Error(AgentError)) {
  run_review_decision(
    flow,
    stage,
    boundary:,
    review_key: "review",
    answered_by: reviewer,
    journal:,
  )
}
