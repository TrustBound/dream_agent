import dream_access.{type Matcher, type ReviewPolicyRef}
import dream_agent/permission.{
  type ReviewSchedule, add_denial, add_escalation, add_reminder,
  create_review_schedule,
}
import gleam/time/duration.{type Duration}

pub fn review_schedule(
  reference: ReviewPolicyRef,
  initial: Matcher,
  next: Matcher,
  remind: Duration,
  escalate: Duration,
  deny: Duration,
) -> ReviewSchedule {
  create_review_schedule(reference, answered_by: initial)
  |> add_reminder(after: remind)
  |> add_escalation(after: escalate, to: next)
  |> add_denial(after: deny, message: "Review expired")
}
