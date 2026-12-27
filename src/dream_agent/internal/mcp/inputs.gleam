//// Shared modern input envelope for tool and content results.

import dream_json/json_decoders.{optional_field_decoder}
import gleam/dict.{type Dict}
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode.{
  type Decoder, dict, dynamic, failure, string, success,
}
import gleam/option.{type Option, None}

pub type Fields {
  Fields(requests: Option(Dict(String, Dynamic)), state: Option(String))
}

pub fn build_inputs() -> Decoder(Fields) {
  use inputs <- optional_field_decoder("inputRequests", dict(string, dynamic))
  use state <- optional_field_decoder("requestState", string)
  case inputs, state {
    None, None ->
      failure(Fields(None, None), expected: "input requests or request state")
    _, _ -> success(Fields(inputs, state))
  }
}
