//// Retain encrypted provider items in private journal data. Only the provider
//// can verify the opaque payload. Rebuild wire fields from checked types.

import dream_agent/failure.{
  type ProviderFailure, InvalidProviderData, InvalidRequest,
  UnsupportedReasoning,
}
import dream_agent/message.{
  type AssistantPart, type ProviderData, Reasoning, create_provider_data,
  get_provider_payload,
}
import gleam/dynamic/decode.{type Decoder, field, list, string, success}
import gleam/json.{type Json, array, object, parse, to_string}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error, try}
import gleam/string.{join}

pub const provider_name = "openai"

type Binding {
  Binding(id: String, summary: List(String), payload: String)
}

pub fn create_part(
  id: String,
  summary: List(String),
  payload: Option(String),
) -> AssistantPart {
  let #(kind, fields) = case payload {
    None -> #("held_reasoning", [])
    Some(value) -> #("encrypted_reasoning", [
      #("encrypted_content", json.string(value)),
    ])
  }
  let data =
    object([
      #("id", json.string(id)),
      #("summary", array(summary, json.string)),
      ..fields
    ])
  Reasoning(
    join(summary, "\n"),
    create_provider_data(provider: provider_name, kind:, payload: data),
  )
}

pub fn build_reasoning(
  summary: String,
  data: ProviderData,
) -> Result(Json, ProviderFailure) {
  case get_provider_payload(data, for: provider_name) {
    Some(#("encrypted_reasoning", payload)) -> restore_item(summary, payload)
    _ -> Error(InvalidRequest(UnsupportedReasoning))
  }
}

fn restore_item(
  summary: String,
  payload: Json,
) -> Result(Json, ProviderFailure) {
  use stored <- try(
    parse(to_string(payload), build_binding()) |> map_error(InvalidProviderData),
  )
  case stored.id, stored.payload, join(stored.summary, "\n") == summary {
    "", _, _ | _, "", _ | _, _, False ->
      Error(InvalidRequest(UnsupportedReasoning))
    _, _, True ->
      Ok(
        object([
          #("type", json.string("reasoning")),
          #("id", json.string(stored.id)),
          #("summary", array(stored.summary, summary_to_json)),
          #("encrypted_content", json.string(stored.payload)),
        ]),
      )
  }
}

fn build_binding() -> Decoder(Binding) {
  use id <- field("id", string)
  use summary <- field("summary", list(string))
  use payload <- field("encrypted_content", string)
  success(Binding(id, summary, payload))
}

fn summary_to_json(text: String) -> Json {
  object([#("type", json.string("summary_text")), #("text", json.string(text))])
}
