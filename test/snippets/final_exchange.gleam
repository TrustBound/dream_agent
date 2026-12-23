import dream_agent/mock_model.{type Exchange, Exchange, create_text_reply}
import dream_agent/provider.{type ModelRequest}
import dream_agent/usage.{type Usage}

pub fn final_exchange(expected: ModelRequest, usage: Usage) -> Exchange {
  let response =
    create_text_reply("Order shipped.", message_id: "answer", usage:)
  Exchange(expected, Ok(response))
}
