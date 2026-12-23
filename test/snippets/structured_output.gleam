import dream_agent/tool.{type ToolOutput, json_output}
import gleam/json.{int, object}

pub fn structured_output(amount: Int) -> ToolOutput {
  json_output(object([#("amount", int(amount))]))
}
