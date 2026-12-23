//// Decode private JSON values for journals and provider messages.

import gleam/dynamic/decode.{
  type Decoder, identity, list, map, one_of, optional, recursive,
}
import gleam/json.{type Json, null, preprocessed_array}
import gleam/option.{type Option, None, Some}

pub fn build_object_decoder() -> Decoder(Json) {
  map(decode.dict(decode.string, recursive(build_json_decoder)), json.dict(
    _,
    identity,
    identity,
  ))
}

pub fn build_json_decoder() -> Decoder(Json) {
  let child = recursive(build_json_decoder)
  let value =
    one_of(map(decode.string, json.string), or: [
      map(decode.int, json.int),
      map(decode.float, json.float),
      map(decode.bool, json.bool),
      map(list(child), preprocessed_array),
      build_object_decoder(),
    ])
  map(optional(value), optional_to_json)
}

fn optional_to_json(value: Option(Json)) -> Json {
  case value {
    None -> null()
    Some(item) -> item
  }
}
