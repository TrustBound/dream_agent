import dream_access.{type Principal}
import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/runtime.{
  type ScheduleWriter, delete_schedule_time, save_schedule,
}
import dream_agent/schedule.{type Schedule, type Timing}
import dream_errors.{type Error}

pub fn change_time(
  plan: Schedule(services, message),
  writer: ScheduleWriter(services, transaction),
  admin: Principal,
) -> Result(ManagedResult(Nil), Error(AgentError)) {
  save_schedule(plan, writer, by: admin)
}

pub fn restore_time(
  plan: Timing(services, message, state),
  writer: ScheduleWriter(services, transaction),
  admin: Principal,
) -> Result(ManagedResult(Nil), Error(AgentError)) {
  delete_schedule_time(plan, writer, by: admin)
}
