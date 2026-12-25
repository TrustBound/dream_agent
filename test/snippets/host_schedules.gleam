import dream_agent/error.{type AgentError}
import dream_agent/runtime.{
  type RuntimeName, type ScheduleRecovery, handle_schedule_tick,
  restore_schedules,
}
import dream_agent/schedule.{type ScheduleClock, type Tick}
import dream_agent/timer.{type TimerUpdate}
import dream_errors.{type Error}

pub fn recover_clock(
  name: RuntimeName(services),
  clock: ScheduleClock,
) -> Result(List(ScheduleRecovery), Error(AgentError)) {
  restore_schedules(name, clock)
}

pub fn deliver_tick(
  tick: Tick,
  name: RuntimeName(services),
  clock: ScheduleClock,
) -> Result(TimerUpdate(Tick, Error(AgentError)), Error(AgentError)) {
  handle_schedule_tick(tick, name, clock)
}
