import dream_agent/error.{type AgentError}
import dream_agent/schedule.{
  type SchedulePlan, type StoredTime, load_schedule_time,
}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn effective_time(
  plan: SchedulePlan(services),
  tenant: String,
  read: fn(String, String) -> Result(Option(StoredTime), Error(AgentError)),
) -> Result(SchedulePlan(services), Error(AgentError)) {
  load_schedule_time(plan, for: tenant, read: read)
}
