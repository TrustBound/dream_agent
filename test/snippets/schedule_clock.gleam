import dream_agent/error.{type AgentError}
import dream_agent/schedule.{
  type ScheduleClock, type SchedulePlan, type Tick, create_schedule_keeper,
}
import dream_agent/timer.{type TimerUpdate, restore_timers}
import dream_errors.{type Error}

pub fn restore_schedule(
  plan: SchedulePlan(services),
  services: services,
  clock: ScheduleClock,
) -> Result(List(TimerUpdate(Tick, Error(AgentError))), Error(AgentError)) {
  create_schedule_keeper(plan, services, clock) |> restore_timers
}
