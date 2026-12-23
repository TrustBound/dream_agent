//// Retain provider proof as opaque data. This is a consistency check on
//// the local journal. Anthropic verifies the signature and account binding.

import dream_agent/failure.{
  type ProviderFailure, InvalidProviderData, InvalidRequest,
  UnsupportedProviderItem, UnsupportedReasoning,
}
import dream_agent/message.{
  type AssistantPart, type ProviderData, ProviderItem, Reasoning,
  create_provider_data, get_provider_payload,
}
import gleam/dynamic/decode.{type Decoder, field, string, success}
import gleam/json.{type Json, object, parse, to_string}
import gleam/option.{Some}
import gleam/result.{map_error, try}

pub type Endpoint {
  Direct
  Bedrock
}

pub fn get_provider_name(endpoint: Endpoint) -> String {
  case endpoint {
    Direct -> "anthropic"
    Bedrock -> "bedrock"
  }
}

pub fn create_signed_part(
  summary: String,
  signature: String,
  endpoint: Endpoint,
) -> AssistantPart {
  let payload =
    object([
      #("thinking", json.string(summary)),
      #("signature", json.string(signature)),
    ])
  Reasoning(
    summary,
    create_provider_data(
      provider: get_provider_name(endpoint),
      kind: "signed_thinking",
      payload:,
    ),
  )
}

pub fn create_redacted_part(data: String, endpoint: Endpoint) -> AssistantPart {
  ProviderItem(create_provider_data(
    provider: get_provider_name(endpoint),
    kind: "redacted_thinking",
    payload: json.string(data),
  ))
}

pub fn build_signed_block(
  summary: String,
  data: ProviderData,
  endpoint: Endpoint,
) -> Result(Json, ProviderFailure) {
  case get_provider_payload(data, for: get_provider_name(endpoint)) {
    Some(#("signed_thinking", payload)) ->
      restore_signed_block(summary, payload)
    _ -> Error(InvalidRequest(UnsupportedReasoning))
  }
}

pub fn build_redacted_block(
  data: ProviderData,
  endpoint: Endpoint,
) -> Result(Json, ProviderFailure) {
  case get_provider_payload(data, for: get_provider_name(endpoint)) {
    Some(#("redacted_thinking", payload)) -> restore_redacted_block(payload)
    _ -> Error(InvalidRequest(UnsupportedProviderItem))
  }
}

fn restore_signed_block(
  summary: String,
  payload: Json,
) -> Result(Json, ProviderFailure) {
  use #(original, signature) <- try(
    parse(to_string(payload), build_binding_decoder())
    |> map_error(InvalidProviderData),
  )
  case summary == original {
    True ->
      Ok(
        object([
          #("type", json.string("thinking")),
          #("thinking", json.string(original)),
          #("signature", json.string(signature)),
        ]),
      )
    False -> Error(InvalidRequest(UnsupportedReasoning))
  }
}

fn build_binding_decoder() -> Decoder(#(String, String)) {
  use original <- field("thinking", string)
  use signature <- field("signature", string)
  success(#(original, signature))
}

fn restore_redacted_block(payload: Json) -> Result(Json, ProviderFailure) {
  use data <- try(
    parse(to_string(payload), string) |> map_error(InvalidProviderData),
  )
  Ok(
    object([
      #("type", json.string("redacted_thinking")),
      #("data", json.string(data)),
    ]),
  )
}
