import dream_agent/wakeup.{
  type Listener, type ListenerFailure, type Signal, handle_signal,
  start_listener,
}
import gleam/option.{type Option}

pub fn connect(
  listen: fn(String) -> Result(Nil, problem),
  discover: fn(String) -> Result(work, problem),
) -> Result(#(Listener(work, problem), work), ListenerFailure(problem)) {
  start_listener(listen:, discover:)
}

pub fn revisit(
  listener: Listener(work, problem),
  signal: Signal,
) -> Result(Option(work), ListenerFailure(problem)) {
  handle_signal(listener, signal)
}
