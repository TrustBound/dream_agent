import dream_agent/error.{type AgentError}
import dream_agent/workflow.{
  type ReviewProgress, type ReviewRecord, get_review_progress,
}
import dream_errors.{type Error}

pub fn review_history(
  first: ReviewRecord(draft, verdict),
  later: List(ReviewRecord(draft, verdict)),
) -> Result(ReviewProgress(draft, verdict), Error(AgentError)) {
  get_review_progress(first, later)
}
