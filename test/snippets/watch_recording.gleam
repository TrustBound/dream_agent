import dream_agent/recorder.{type Recorder, create_monitor}
import gleam/erlang/process.{
  type Down, type Selector, new_selector, select_specific_monitor,
}
import gleam/function.{identity}

pub fn watch_recording(active: Recorder) -> Selector(Down) {
  new_selector() |> select_specific_monitor(create_monitor(active), identity)
}
