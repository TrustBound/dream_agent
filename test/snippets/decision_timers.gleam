import dream_agent/timer.{
  type DecisionTimer, type TimerKeeper, type TimerUpdate, handle_timer,
  restore_timers,
}

pub fn recover(
  keeper: TimerKeeper(key, problem),
) -> Result(List(TimerUpdate(key, problem)), problem) {
  restore_timers(keeper)
}

pub fn wake(
  timer: DecisionTimer(key),
  keeper: TimerKeeper(key, problem),
) -> TimerUpdate(key, problem) {
  handle_timer(timer, keeper)
}
