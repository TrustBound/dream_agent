//// Decode one Messages event. Check the outer SSE name independently of
//// the inner type. Keep any failed decode private to the adapter.

import dream_agent/failure.{
  type ProviderFailure, InvalidProviderData, ResponseUnreadable,
}
import dream_agent/provider.{type ServerEvent}
import dream_agent/usage.{type Usage, Usage}
import gleam/bit_array.{from_string}
import gleam/dict.{is_empty}
import gleam/dynamic/decode.{
  type Decoder, at, bool, dict, dynamic, failure, field, int, list, map,
  optional, optional_field, string, success, then,
}
import gleam/json.{parse_bits}
import gleam/option.{type Option, None}
import gleam/result.{map_error, try}

pub type Event {
  Ping
  Problem(code: String, message: String)
  Start(id: String, usage: Usage)
  Begin(index: Int, block: Block)
  Fragment(index: Int, fragment: Fragment)
  Close(index: Int, incomplete: Bool)
  Update(reason: Option(String), counts: Counts)
  Finish
}

pub type Counts {
  Counts(
    input: Option(Int),
    output: Int,
    writes: Option(Int),
    reads: Option(Int),
  )
}

pub type Block {
  Thinking
  Redacted(data: String)
  Text(text: String)
  Call(id: String, name: String)
}

pub type Fragment {
  Summary(text: String)
  Signature(value: String)
  Words(text: String)
  Arguments(text: String)
}

pub fn parse_event(event: ServerEvent) -> Result(Event, ProviderFailure) {
  use #(kind, value) <- try(parse_message(from_string(event.data)))
  case event.name == kind {
    True -> Ok(value)
    False -> Error(ResponseUnreadable("Event name does not match its payload"))
  }
}

pub fn parse_message(
  data: BitArray,
) -> Result(#(String, Event), ProviderFailure) {
  parse_bits(data, build_event_decoder()) |> map_error(InvalidProviderData)
}

fn build_event_decoder() -> Decoder(#(String, Event)) {
  use kind <- field("type", string)
  use event <- then(build_payload(kind))
  success(#(kind, event))
}

fn build_payload(kind: String) -> Decoder(Event) {
  case kind {
    "ping" -> success(Ping)
    "error" -> at(["error"], build_problem())
    "message_start" -> at(["message"], build_start())
    "content_block_start" -> build_begin()
    "content_block_delta" -> build_fragment()
    "content_block_stop" -> build_close()
    "message_delta" -> build_update()
    "message_stop" -> success(Finish)
    _ -> failure(Ping, "supported Messages event")
  }
}

fn build_problem() -> Decoder(Event) {
  use kind <- field("type", string)
  use message <- field("message", string)
  success(Problem(kind, message))
}

fn build_start() -> Decoder(Event) {
  use role <- field("role", string)
  use id <- field("id", string)
  use content <- field("content", list(dynamic))
  use usage <- field("usage", build_usage())
  case role, content {
    "assistant", [] -> success(Start(id, usage))
    _, _ -> failure(Ping, "empty assistant message")
  }
}

fn build_usage() -> Decoder(Usage) {
  use input <- field("input_tokens", int)
  use output <- field("output_tokens", int)
  use writes <- optional_field("cache_creation_input_tokens", 0, int)
  use reads <- optional_field("cache_read_input_tokens", 0, int)
  success(Usage(input, output, writes, reads, 1, 0))
}

fn build_begin() -> Decoder(Event) {
  use index <- field("index", int)
  use block <- field("content_block", build_block())
  success(Begin(index, block))
}

fn build_block() -> Decoder(Block) {
  use kind <- field("type", string)
  route_block(kind)
}

fn route_block(kind: String) -> Decoder(Block) {
  case kind {
    "text" -> map(at(["text"], string), Text)
    "thinking" -> build_thinking()
    "redacted_thinking" -> map(at(["data"], string), Redacted)
    "tool_use" -> build_call()
    _ -> failure(Text(""), "supported content block")
  }
}

fn build_thinking() -> Decoder(Block) {
  use text <- field("thinking", string)
  use signature <- optional_field("signature", "", string)
  case text, signature {
    "", "" -> success(Thinking)
    _, _ -> failure(Thinking, "empty initial thinking block")
  }
}

fn build_call() -> Decoder(Block) {
  use id <- field("id", string)
  use name <- field("name", string)
  use input <- field("input", dict(string, dynamic))
  case is_empty(input) {
    True -> success(Call(id, name))
    False -> failure(Text(""), "empty initial tool input")
  }
}

fn build_fragment() -> Decoder(Event) {
  use index <- field("index", int)
  use piece <- field("delta", build_piece())
  success(Fragment(index, piece))
}

fn build_piece() -> Decoder(Fragment) {
  use kind <- field("type", string)
  route_piece(kind)
}

fn route_piece(kind: String) -> Decoder(Fragment) {
  case kind {
    "thinking_delta" -> map(at(["thinking"], string), Summary)
    "signature_delta" -> map(at(["signature"], string), Signature)
    "text_delta" -> map(at(["text"], string), Words)
    "input_json_delta" -> map(at(["partial_json"], string), Arguments)
    _ -> failure(Words(""), "supported content delta")
  }
}

fn build_close() -> Decoder(Event) {
  use index <- field("index", int)
  use incomplete <- optional_field("incomplete", False, bool)
  success(Close(index, incomplete))
}

fn build_update() -> Decoder(Event) {
  use reason <- field("delta", build_stop())
  use counts <- field("usage", build_counts())
  success(Update(reason, counts))
}

fn build_stop() -> Decoder(Option(String)) {
  use reason <- optional_field("stop_reason", None, optional(string))
  success(reason)
}

fn build_counts() -> Decoder(Counts) {
  use input <- optional_field("input_tokens", None, optional(int))
  use output <- field("output_tokens", int)
  use writes <- optional_field(
    "cache_creation_input_tokens",
    None,
    optional(int),
  )
  use reads <- optional_field("cache_read_input_tokens", None, optional(int))
  success(Counts(input, output, writes, reads))
}
