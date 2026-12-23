//// Encode authorized Messages content. The adapter does not parse a notice
//// as instructions or reveal the private reason attached to an outcome.

import dream_agent/failure.{
  type ProviderFailure, InvalidRequest, InvalidTextDocument, PartialByte,
  UnsupportedDocument,
}
import dream_agent/internal/anthropic/binding.{
  type Endpoint, build_redacted_block, build_signed_block,
}
import dream_agent/message.{
  type AssistantPart, type ResultPart, type ToolOutcome, type ToolResult,
  type UserPart, AssistantText, Cancelled, Denied, Failed, Notice,
  OutcomeUnknown, ProviderItem, Reasoning, ResultDocument, ResultImage,
  ResultText, Succeeded, ToolUse, UserDocument, UserImage, UserText,
}
import gleam/bit_array.{base64_encode, bit_size, to_string}
import gleam/json.{type Json, bool, object, preprocessed_array, string}
import gleam/list.{append, try_map}
import gleam/result.{try}

pub fn build_text(text: String) -> Json {
  build_text_block(text, [])
}

pub fn build_text_block(text: String, settings: List(#(String, Json))) -> Json {
  object([#("type", string("text")), #("text", string(text)), ..settings])
}

pub fn user_to_block(part: UserPart) -> Result(Json, ProviderFailure) {
  case part {
    UserText(text) -> Ok(build_text(text))
    UserImage(media, data) -> build_image(media, data)
    UserDocument(media, name, data) -> build_document(media, name, data)
    Notice(from, text) -> Ok(build_notice(from, text))
  }
}

pub fn assistant_to_block(
  part: AssistantPart,
  endpoint: Endpoint,
) -> Result(Json, ProviderFailure) {
  case part {
    AssistantText(text) -> Ok(build_text(text))
    ToolUse(id, name, arguments) ->
      Ok(
        object([
          #("type", string("tool_use")),
          #("id", string(id)),
          #("name", string(name)),
          #("input", arguments),
        ]),
      )
    Reasoning(summary, data) -> build_signed_block(summary, data, endpoint)
    ProviderItem(data) -> build_redacted_block(data, endpoint)
  }
}

pub fn result_to_block(result: ToolResult) -> Result(Json, ProviderFailure) {
  use parts <- try(try_map(result.parts, result_part_to_block))
  let fields = [
    #("type", string("tool_result")),
    #("tool_use_id", string(result.call_id)),
  ]
  let content = build_result_fields(result.outcome, parts)
  Ok(object(append(fields, content)))
}

fn build_notice(from: String, text: String) -> Json {
  object([
    #("type", string("notice")),
    #("from", string(from)),
    #("text", string(text)),
  ])
  |> json.to_string
  |> build_text
}

fn build_result_fields(
  outcome: ToolOutcome,
  parts: List(Json),
) -> List(#(String, Json)) {
  case outcome {
    Succeeded -> build_content_fields(parts)
    Failed -> build_error_fields(parts)
    Denied(_, _) ->
      build_error_fields([build_text("Tool call denied."), ..parts])
    Cancelled(_, _) ->
      build_error_fields([build_text("Tool call cancelled."), ..parts])
    OutcomeUnknown ->
      build_content_fields([
        build_text("Outcome unknown. The action may have taken effect."),
        ..parts
      ])
  }
}

fn build_error_fields(parts: List(Json)) -> List(#(String, Json)) {
  [#("is_error", bool(True)), ..build_content_fields(parts)]
}

fn build_content_fields(parts: List(Json)) -> List(#(String, Json)) {
  case parts {
    [] -> []
    _ -> [#("content", preprocessed_array(parts))]
  }
}

fn result_part_to_block(part: ResultPart) -> Result(Json, ProviderFailure) {
  case part {
    ResultText(text) -> Ok(build_text(text))
    ResultImage(media, data) -> build_image(media, data)
    ResultDocument(media, name, data) -> build_document(media, name, data)
  }
}

fn build_image(media: String, data: BitArray) -> Result(Json, ProviderFailure) {
  use source <- try(build_binary_source(media, data))
  Ok(object([#("type", string("image")), #("source", source)]))
}

fn build_document(
  media: String,
  name: String,
  data: BitArray,
) -> Result(Json, ProviderFailure) {
  use source <- try(build_document_source(media, data))
  Ok(
    object([
      #("type", string("document")),
      #("title", string(name)),
      #("source", source),
    ]),
  )
}

fn build_document_source(
  media: String,
  data: BitArray,
) -> Result(Json, ProviderFailure) {
  case media {
    "application/pdf" -> build_binary_source(media, data)
    "text/plain" -> build_text_source(media, data)
    _ -> Error(InvalidRequest(UnsupportedDocument))
  }
}

fn build_text_source(
  media: String,
  data: BitArray,
) -> Result(Json, ProviderFailure) {
  case to_string(data) {
    Ok(text) -> Ok(build_source("text", media, text))
    Error(Nil) -> Error(InvalidRequest(InvalidTextDocument))
  }
}

fn build_binary_source(
  media: String,
  data: BitArray,
) -> Result(Json, ProviderFailure) {
  case bit_size(data) % 8 {
    0 -> Ok(build_source("base64", media, base64_encode(data, True)))
    _ -> Error(InvalidRequest(PartialByte))
  }
}

fn build_source(kind: String, media: String, data: String) -> Json {
  object([
    #("type", string(kind)),
    #("media_type", string(media)),
    #("data", string(data)),
  ])
}
