import dream_agent/schedule.{type Schedule, validate_schedule}
import dream_agent/topic.{type MessageId}
import gleam/result.{map}
import gleam/time/timestamp.{type Timestamp}

pub fn build_tick(
  schedule: Schedule(services, message),
  planned: Timestamp,
  id: MessageId,
) {
  use plan <- map(validate_schedule(schedule))
  plan.build(planned, id)
}
