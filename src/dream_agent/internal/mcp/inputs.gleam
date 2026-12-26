//// Shared modern input envelope for tool and content results.

import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode.{
  type Decoder, dict, dynamic, failure, map, optional_field, string, success,
}
import gleam/option.{type Option, None, Some}

pub type Fields {
  Fields(requests: Option(Dict(String, Dynamic)), state: Option(String))
}

pub fn build_inputs() -> Decoder(Fields) {
  use inputs <- optional_field(
    "inputRequests",
    None,
    map(dict(string, dynamic), Some),
  )
  use state <- optional_field("requestState", None, map(string, Some))
  case inputs, state {
    None, None ->
      failure(Fields(None, None), expected: "input requests or request state")
    _, _ -> success(Fields(inputs, state))
  }
}
