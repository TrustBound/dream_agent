//// Drive previously committed stage receipts from a fresh VM.

import dream_agent/workflow_test.{resume_fixture_stage}
import gleam/io.{println}

pub fn main() -> Nil {
  let scenario = exchange("scenario")
  resume_fixture_stage(scenario, read_slot)
  println("recovered")
}

@external(erlang, "dream_agent_model_step_fixture", "exchange")
fn exchange(command: String) -> String

fn read_slot(key: String) -> String {
  case exchange(key) {
    "stop fixture VM" -> halt()
    value -> value
  }
}

@external(erlang, "erlang", "halt")
fn halt() -> String
