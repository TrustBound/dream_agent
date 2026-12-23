//// Keep instruction ordering and untrusted notice encoding consistent.

import dream_agent/provider.{
  type InstructionBlock, CurrentInstructions, StableInstructions,
}
import gleam/json.{object, string, to_string}

pub fn is_stable(block: InstructionBlock) -> Bool {
  case block {
    StableInstructions(_) -> True
    CurrentInstructions(_) -> False
  }
}

pub fn serialize_notice(from: String, text: String) -> String {
  object([
    #("type", string("notice")),
    #("from", string(from)),
    #("text", string(text)),
  ])
  |> to_string
}
