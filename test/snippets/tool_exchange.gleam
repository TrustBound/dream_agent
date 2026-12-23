import dream_agent/mock_model.{type Exchange, Exchange, create_tool_reply}
import dream_agent/provider.{type ModelRequest}
import dream_agent/usage.{type Usage}
import gleam/json.{type Json}

pub fn tool_exchange(
  expected: ModelRequest,
  arguments: Json,
  usage: Usage,
) -> Exchange {
  let response =
    create_tool_reply(
      name: "lookup",
      arguments:,
      call_id: "call",
      message_id: "proposal",
      usage:,
    )
  Exchange(expected, Ok(response))
}
