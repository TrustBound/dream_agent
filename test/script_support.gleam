//// Collect all provider observations through the script's terminal event.

import dream_agent/mock_model.{type ScriptEvent, Closed, Received}
import gleam/erlang/process.{type Subject, receive_forever}
import gleam/list.{reverse}

pub fn load_script_events(events: Subject(ScriptEvent)) -> List(ScriptEvent) {
  load_events(events, [])
}

fn load_events(
  events: Subject(ScriptEvent),
  seen: List(ScriptEvent),
) -> List(ScriptEvent) {
  case receive_forever(events) {
    Closed(remaining) -> reverse([Closed(remaining), ..seen])
    Received(request) -> load_events(events, [Received(request), ..seen])
  }
}
