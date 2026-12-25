import dream_agent/runtime.{
  type IdleAction, type Runtime, type WaitingWorker, get_idle_action,
}
import gleam/option.{type Option}
import gleam/time/duration.{type Duration}

pub fn parking(
  runtime: Runtime(services),
  original: WaitingWorker,
  current: Option(WaitingWorker),
  elapsed: Duration,
) -> IdleAction {
  get_idle_action(runtime, waiting: original, current:, elapsed:)
}
