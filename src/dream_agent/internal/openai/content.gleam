//// Encode authorized input without exposing internal decision or actor metadata.

import dream_agent/failure.{
  type ProviderFailure, InvalidRequest, MissingImageDetail, PartialByte,
  UnsupportedProviderItem,
}
import dream_agent/internal/openai/binding.{build_reasoning}
import dream_agent/message.{
  type AssistantPart, type ResultPart, type ToolOutcome, type ToolResult,
  type UserPart, AssistantText, Cancelled, Denied, Failed, Notice,
  OutcomeUnknown, ProviderItem, Reasoning, ResultDocument, ResultImage,
  ResultText, Succeeded, ToolUse, UserDocument, UserImage, UserText,
}
import gleam/bit_array.{base64_encode, bit_size}
import gleam/json.{type Json, object, preprocessed_array, string, to_string}
import gleam/list.{try_map}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

pub fn build_message(role: String, content: Json) -> Json {
  object([
    #("type", string("message")),
    #("role", string(role)),
    #("content", content),
  ])
}

pub fn build_input(
  parts: List(UserPart),
  detail: Option(String),
) -> Result(Json, ProviderFailure) {
  use content <- try(try_map(parts, user_to_item(_, detail)))
  Ok(build_message("user", preprocessed_array(content)))
}

pub fn assistant_to_item(part: AssistantPart) -> Result(Json, ProviderFailure) {
  case part {
    AssistantText(text) -> Ok(build_message("assistant", string(text)))
    ToolUse(id, name, arguments) ->
      Ok(
        object([
          #("type", string("function_call")),
          #("call_id", string(id)),
          #("name", string(name)),
          #("arguments", string(to_string(arguments))),
        ]),
      )
    Reasoning(summary, data) -> build_reasoning(summary, data)
    ProviderItem(_) -> Error(InvalidRequest(UnsupportedProviderItem))
  }
}

pub fn result_to_item(
  result: ToolResult,
  detail: Option(String),
) -> Result(Json, ProviderFailure) {
  use parts <- try(try_map(result.parts, result_part_to_item(_, detail)))
  Ok(
    object([
      #("type", string("function_call_output")),
      #("call_id", string(result.call_id)),
      #("output", build_output(add_outcome(parts, result.outcome))),
    ]),
  )
}

fn build_output(parts: List(Json)) -> Json {
  case parts {
    [] -> string("")
    _ -> preprocessed_array(parts)
  }
}

fn add_outcome(parts: List(Json), outcome: ToolOutcome) -> List(Json) {
  case outcome {
    Succeeded -> parts
    Failed -> [build_text("Tool call failed."), ..parts]
    Denied(_, _) -> [build_text("Tool call denied."), ..parts]
    Cancelled(_, _) -> [build_text("Tool call cancelled."), ..parts]
    OutcomeUnknown -> [
      build_text("Outcome unknown. The action may have taken effect."),
      ..parts
    ]
  }
}

fn user_to_item(
  part: UserPart,
  detail: Option(String),
) -> Result(Json, ProviderFailure) {
  case part {
    UserText(text) -> Ok(build_text(text))
    Notice(from, text) ->
      Ok(
        build_text(
          to_string(
            object([
              #("type", string("notice")),
              #("from", string(from)),
              #("text", string(text)),
            ]),
          ),
        ),
      )
    UserImage(media, data) -> build_image(media, data, detail)
    UserDocument(media, name, data) -> build_file(media, name, data)
  }
}

fn result_part_to_item(
  part: ResultPart,
  detail: Option(String),
) -> Result(Json, ProviderFailure) {
  case part {
    ResultText(text) -> Ok(build_text(text))
    ResultImage(media, data) -> build_image(media, data, detail)
    ResultDocument(media, name, data) -> build_file(media, name, data)
  }
}

fn build_text(text: String) -> Json {
  object([#("type", string("input_text")), #("text", string(text))])
}

fn build_image(
  media: String,
  data: BitArray,
  detail: Option(String),
) -> Result(Json, ProviderFailure) {
  case detail {
    None -> Error(InvalidRequest(MissingImageDetail))
    Some(fidelity) -> {
      use url <- try(build_data_url(media, data))
      Ok(
        object([
          #("type", string("input_image")),
          #("image_url", url),
          #("detail", string(fidelity)),
        ]),
      )
    }
  }
}

fn build_file(
  media: String,
  name: String,
  data: BitArray,
) -> Result(Json, ProviderFailure) {
  use url <- try(build_data_url(media, data))
  Ok(
    object([
      #("type", string("input_file")),
      #("filename", string(name)),
      #("file_data", url),
    ]),
  )
}

fn build_data_url(
  media: String,
  data: BitArray,
) -> Result(Json, ProviderFailure) {
  case bit_size(data) % 8 {
    0 -> Ok(string("data:" <> media <> ";base64," <> base64_encode(data, True)))
    _ -> Error(InvalidRequest(PartialByte))
  }
}
