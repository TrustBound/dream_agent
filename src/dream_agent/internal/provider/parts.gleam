//// Interpret tool proposals only after the transport reports its actual stop.
//// Incomplete responses may retain finished text without authorizing a call.

import dream_agent/failure.{
  type ProviderFailure, InvalidProviderData, ResponseUnreadable,
}
import dream_agent/internal/provider/value.{build_object_decoder}
import dream_agent/message.{type AssistantPart, ToolUse}
import dream_agent/provider.{
  type StopReason, EndOfTurn, StopSequenceReached, ToolUseRequested,
}
import gleam/json.{type Json, object, parse}
import gleam/list.{filter_map, length, reverse, try_map, unique}
import gleam/result.{map_error, try}
import gleam/string.{concat}

pub type Part {
  Complete(part: AssistantPart)
  Proposed(id: String, name: String, chunks: List(String))
  Interrupted
}

pub fn build_parts(
  parts: List(Part),
  stop: StopReason,
) -> Result(#(List(AssistantPart), Int), ProviderFailure) {
  case stop {
    ToolUseRequested -> build_proposals(parts)
    EndOfTurn | StopSequenceReached -> build_complete_parts(parts)
    _ -> Ok(#(filter_map(parts, find_complete_part), 0))
  }
}

fn build_complete_parts(
  parts: List(Part),
) -> Result(#(List(AssistantPart), Int), ProviderFailure) {
  let complete = filter_map(parts, find_complete_part)
  case length(complete) == length(parts) {
    True -> Ok(#(complete, 0))
    False -> Error(ResponseUnreadable("Incomplete turn or missing tool stop"))
  }
}

fn find_complete_part(part: Part) -> Result(AssistantPart, Nil) {
  case part {
    Complete(part) -> Ok(part)
    _ -> Error(Nil)
  }
}

fn build_proposals(
  parts: List(Part),
) -> Result(#(List(AssistantPart), Int), ProviderFailure) {
  let calls = filter_map(parts, find_id)
  use _ <- try(validate_calls(calls))
  use complete <- try(try_map(parts, part_to_assistant))
  Ok(#(complete, length(calls)))
}

fn validate_calls(calls: List(String)) -> Result(Nil, ProviderFailure) {
  case calls, unique(calls) == calls {
    [_, ..], True -> Ok(Nil)
    _, _ -> Error(ResponseUnreadable("Missing or ambiguous tool call"))
  }
}

fn find_id(part: Part) -> Result(String, Nil) {
  case part {
    Proposed(id, _, _) -> Ok(id)
    _ -> Error(Nil)
  }
}

fn part_to_assistant(part: Part) -> Result(AssistantPart, ProviderFailure) {
  case part {
    Complete(part) -> Ok(part)
    Proposed(id, name, chunks) -> build_proposal(id, name, chunks)
    Interrupted -> Error(ResponseUnreadable("Incomplete tool turn"))
  }
}

fn build_proposal(
  id: String,
  name: String,
  chunks: List(String),
) -> Result(AssistantPart, ProviderFailure) {
  use arguments <- try(parse_arguments(chunks))
  Ok(ToolUse(id, name, arguments))
}

fn parse_arguments(chunks: List(String)) -> Result(Json, ProviderFailure) {
  case chunks {
    [] -> Ok(object([]))
    _ ->
      parse(concat(reverse(chunks)), build_object_decoder())
      |> map_error(InvalidProviderData)
  }
}
