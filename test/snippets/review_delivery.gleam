import dream_agent/error.{type AgentError}
import dream_agent/workflow.{
  type FeedbackReceipt, type ReviewRound, save_review_feedback,
}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn review_delivery(
  round: ReviewRound(draft, verdict),
  commit: fn(ReviewRound(draft, verdict)) ->
    Result(FeedbackReceipt, Error(AgentError)),
) -> Result(Option(FeedbackReceipt), Error(AgentError)) {
  save_review_feedback(round, commit)
}
