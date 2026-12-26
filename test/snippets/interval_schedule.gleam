import dream_agent/error.{type AgentError}
import dream_agent/schedule.{
  type ScheduleDraft, type SchedulePlan, every, get_next_occurrence,
  get_postgres_occurrence, validate_schedule,
}
import dream_errors.{type Error}
import gleam/time/duration.{type Duration}
import gleam/time/timestamp.{type Timestamp}

pub fn recurring(
  draft: ScheduleDraft(services, message),
  period: Duration,
) -> Result(SchedulePlan(services), Error(AgentError)) {
  draft |> every(period) |> validate_schedule
}

pub fn advance_clock(
  plan: SchedulePlan(services),
  anchor: Timestamp,
) -> Result(Timestamp, Error(AgentError)) {
  get_next_occurrence(plan, after: anchor)
}

pub fn plan_stored_tick(
  plan: SchedulePlan(services),
  anchor: Timestamp,
) -> Result(Timestamp, Error(AgentError)) {
  get_postgres_occurrence(plan, after: anchor)
}
