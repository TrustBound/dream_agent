import dream_access.{type Approval}
import dream_agent/error.{type AgentError}
import dream_agent/permission.{
  type ReviewPlan, type ReviewSchedule, build_review_plan,
}
import dream_errors.{type Error}
import gleam/time/timestamp.{type Timestamp}

pub fn review_plan(
  approval: Approval,
  schedules: List(ReviewSchedule),
  opened: Timestamp,
) -> Result(ReviewPlan, Error(AgentError)) {
  build_review_plan(approval, schedules, opened_at: opened)
}
