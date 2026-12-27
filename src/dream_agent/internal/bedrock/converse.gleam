//// The Bedrock runtime supplies the response identity via its HTTP request
//// ID. A Converse stop is provisional until the trailing usage event arrives.

import dream_agent/bedrock_stream.{type Event}
import dream_agent/failure.{
  type ProviderFailure, InvalidProviderData, ResponseUnreadable,
}
import dream_agent/internal/provider/parts.{
  type Part, Complete, Proposed, build_parts,
}
import dream_agent/message.{AssistantText}
import dream_agent/provider.{
  type ModelEvent, type ModelResponse, type StopReason, type StreamStep,
  ContextFull, EndOfTurn, ModelResponse, OutputTokensReached, Reading,
  ResponseIncomplete, ResponseReady, StopSequenceReached, TextDelta,
  ToolInputDelta, ToolUseRequested,
}
import dream_agent/usage.{type Usage, Usage}
import dream_json/json_decoders.{optional_field_decoder}
import gleam/dict.{to_list}
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode.{
  type Decoder, at, dict, dynamic, failure, field, int, map, optional_field,
  string, success,
}
import gleam/erlang/process.{type Subject, send}
import gleam/json.{parse_bits}
import gleam/list.{reverse}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error, try}
import gleam/string.{concat}

pub opaque type State {
  State(
    id: String,
    events: Subject(ModelEvent),
    stage: Stage,
    index: Int,
    parts: List(Part),
  )
}

type Stage {
  Waiting
  Between
  Writing(pieces: List(String))
  Calling(id: String, name: String, pieces: List(String))
  Stopped(reason: StopReason)
}

type Change {
  Begin(role: String)
  Start(index: Int, id: String, name: String)
  Text(index: Int, text: String)
  Input(index: Int, fragment: String)
  Close(index: Int)
  Stop(reason: String)
  Metadata(usage: Usage)
}

type Progress =
  Result(StreamStep(State, ModelResponse), ProviderFailure)

pub fn create_state(id: String, events: Subject(ModelEvent)) -> State {
  State(id, events, Waiting, 0, [])
}

pub fn apply_event(state: State, event: Event) -> Progress {
  use decoder <- try(get_decoder(event.name))
  use change <- try(
    parse_bits(event.payload, decoder) |> map_error(InvalidProviderData),
  )
  apply_change(state, change)
}

fn get_decoder(name: String) -> Result(Decoder(Change), ProviderFailure) {
  case name {
    "messageStart" -> Ok(map(at(["role"], string), Begin))
    "contentBlockStart" -> Ok(build_start())
    "contentBlockDelta" -> Ok(build_delta())
    "contentBlockStop" -> Ok(map(at(["contentBlockIndex"], int), Close))
    "messageStop" -> Ok(map(at(["stopReason"], string), Stop))
    "metadata" -> Ok(at(["usage"], build_usage()))
    _ -> Error(ResponseUnreadable("Unsupported Converse event"))
  }
}

fn build_start() -> Decoder(Change) {
  use index <- field("contentBlockIndex", int)
  use start <- field("start", dict(string, dynamic))
  case to_list(start) {
    [#("toolUse", _)] -> at(["start", "toolUse"], build_call(index))
    _ -> failure(Close(index), "one client tool start")
  }
}

fn build_call(index: Int) -> Decoder(Change) {
  use id <- field("toolUseId", string)
  use name <- field("name", string)
  use kind <- optional_field_decoder("type", string)
  validate_call(index, id, name, kind)
}

fn validate_call(
  index: Int,
  id: String,
  name: String,
  kind: Option(String),
) -> Decoder(Change) {
  case kind, id, name {
    None, _, _ if id != "" && name != "" -> success(Start(index, id, name))
    _, _, _ -> failure(Close(index), "named client tool")
  }
}

fn build_delta() -> Decoder(Change) {
  use index <- field("contentBlockIndex", int)
  use delta <- field("delta", dict(string, dynamic))
  route_delta(index, to_list(delta))
}

fn route_delta(
  index: Int,
  members: List(#(String, Dynamic)),
) -> Decoder(Change) {
  case members {
    [#("text", _)] -> map(at(["delta", "text"], string), Text(index, _))
    [#("toolUse", _)] ->
      map(at(["delta", "toolUse", "input"], string), Input(index, _))
    _ -> failure(Close(index), "one text or client tool delta")
  }
}

fn build_usage() -> Decoder(Change) {
  use input <- field("inputTokens", int)
  use output <- field("outputTokens", int)
  use _ <- field("totalTokens", int)
  use writes <- optional_field("cacheWriteInputTokens", 0, int)
  use reads <- optional_field("cacheReadInputTokens", 0, int)
  success(Metadata(Usage(input, output, writes, reads, 1, 0)))
}

fn apply_change(state: State, change: Change) -> Progress {
  case state.stage, change {
    Waiting, Begin("assistant") -> apply_stage(state, Between)
    Between, Start(i, id, name) if i == state.index ->
      apply_stage(state, Calling(id, name, []))
    Between, Text(i, text) if i == state.index -> add_text(state, [], text)
    Writing(parts), Text(i, text) if i == state.index ->
      add_text(state, parts, text)
    Calling(id, name, pieces), Input(i, fragment) if i == state.index ->
      add_input(state, id, name, pieces, fragment)
    Calling(id, name, pieces), Close(i) if i == state.index ->
      add_part(state, Proposed(id, name, pieces))
    Writing(pieces), Close(i) if i == state.index ->
      add_part(state, Complete(AssistantText(concat(reverse(pieces)))))
    Between, Stop(reason) -> apply_stop(state, reason)
    Stopped(reason), Metadata(usage) -> build_receipt(state, reason, usage)
    _, _ -> Error(ResponseUnreadable("Unexpected Converse event"))
  }
}

fn add_input(
  state: State,
  id: String,
  name: String,
  pieces: List(String),
  fragment: String,
) -> Progress {
  send(state.events, ToolInputDelta(id, fragment))
  apply_stage(state, Calling(id, name, [fragment, ..pieces]))
}

fn apply_stage(state: State, stage: Stage) -> Progress {
  Ok(Reading(State(..state, stage:)))
}

fn add_text(state: State, pieces: List(String), text: String) -> Progress {
  send(state.events, TextDelta(text))
  apply_stage(state, Writing([text, ..pieces]))
}

fn add_part(state: State, part: Part) -> Progress {
  apply_stage(
    State(..state, index: state.index + 1, parts: [part, ..state.parts]),
    Between,
  )
}

fn apply_stop(state: State, reason: String) -> Progress {
  case reason {
    "end_turn" -> apply_stage(state, Stopped(EndOfTurn))
    "tool_use" -> apply_stage(state, Stopped(ToolUseRequested))
    "max_tokens" -> apply_stage(state, Stopped(OutputTokensReached))
    "stop_sequence" -> apply_stage(state, Stopped(StopSequenceReached))
    "model_context_window_exceeded" -> apply_stage(state, Stopped(ContextFull))
    "guardrail_intervened"
    | "content_filtered"
    | "malformed_model_output"
    | "malformed_tool_use" ->
      apply_stage(state, Stopped(ResponseIncomplete(Some(reason))))
    _ -> Error(ResponseUnreadable("Unknown Converse stop reason"))
  }
}

fn build_receipt(state: State, reason: StopReason, usage: Usage) -> Progress {
  use #(parts, calls) <- try(build_parts(reverse(state.parts), reason))
  Ok(
    ResponseReady(ModelResponse(
      state.id,
      parts,
      reason,
      Usage(..usage, tool_uses: calls),
      None,
      None,
    )),
  )
}
