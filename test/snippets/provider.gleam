import dream_agent/message.{create_provider_data, get_provider_payload}
import gleam/json.{type Json, string}
import gleam/option.{type Option}

pub fn provider() -> Option(#(String, Json)) {
  let data =
    create_provider_data(
      provider: "example",
      kind: "signature",
      payload: string("abc"),
    )
  get_provider_payload(data, for: "example")
}
