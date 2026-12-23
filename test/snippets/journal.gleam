import dream_agent/error.{type AgentError}
import dream_agent/message.{
  type Message, AssistantMessage, AssistantText, ToolUse, deserialize_message,
  serialize_message,
}
import dream_errors.{type Error}
import gleam/json.{object}

pub fn journal() -> Result(Message, Error(AgentError)) {
  AssistantMessage([
    AssistantText("Checking"),
    ToolUse("c1", "lookup", object([])),
  ])
  |> serialize_message
  |> deserialize_message
}
