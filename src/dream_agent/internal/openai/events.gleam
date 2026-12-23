//// Decode Responses envelopes, preserving provider identities and disposition.

import dream_agent/failure.{
  type ProviderFailure, InvalidProviderData, ResponseUnreadable,
}
import dream_agent/provider.{type ServerEvent}
import gleam/dynamic/decode.{
  type Decoder, at, failure, field, int, list, map, optional, optional_field,
  string, success, then,
}
import gleam/json.{parse}
import gleam/option.{type Option, None}
import gleam/result.{map_error, try}

pub type Event {
  Created(id: String)
  Advanced(id: String)
  Added(index: Int, header: Header)
  Delta(index: Int, id: String, channel: Channel, value: String)
  Closed(index: Int, item: Item)
  Finished(response: Response)
  Problem(code: Option(String), message: String)
  Failed(id: String, code: String, message: String)
  Progress
}

pub type Header {
  SummaryItem(id: String)
  Message(id: String)
  Function(id: String, call_id: String, name: String)
}

pub type Channel {
  SummaryText(index: Int)
  Text(index: Int)
  Refusal(index: Int)
  Arguments
}

pub type Item {
  Item(
    header: Header,
    status: Option(String),
    parts: List(Part),
    sealed: Option(String),
  )
}

pub type Part {
  Summary(text: String)
  Words(text: String)
  Refused(text: String)
  Input(arguments: String)
}

pub type Response {
  Response(id: String, output: List(Item), counts: Counts, finish: Finish)
}

pub type Finish {
  Complete
  Interrupted(reason: Option(String))
}

pub type Counts {
  Counts(input: Int, output: Int, written: Int, cached: Int)
}

pub fn parse_event(event: ServerEvent) -> Result(Event, ProviderFailure) {
  use #(kind, decoded) <- try(
    parse(event.data, build_event()) |> map_error(InvalidProviderData),
  )
  validate_name(event.name, kind, decoded)
}

fn validate_name(
  label: String,
  kind: String,
  decoded: Event,
) -> Result(Event, ProviderFailure) {
  case label {
    "message" -> Ok(decoded)
    name if name == kind -> Ok(decoded)
    _ -> Error(ResponseUnreadable("Event name does not match its payload"))
  }
}

fn build_event() -> Decoder(#(String, Event)) {
  use kind <- field("type", string)
  use event <- then(build_payload(kind))
  success(#(kind, event))
}

fn build_payload(kind: String) -> Decoder(Event) {
  case kind {
    "response.created" -> map(at(["response", "id"], string), Created)
    "response.in_progress" | "response.queued" ->
      map(at(["response", "id"], string), Advanced)
    "response.output_item.added" -> build_added()
    "response.output_item.done" -> build_closed()
    "response.reasoning_summary_text.delta" -> build_summary_delta()
    "response.reasoning_summary_part.added"
    | "response.reasoning_summary_part.done"
    | "response.reasoning_summary_text.done" -> success(Progress)
    "response.output_text.delta" -> build_text_delta(Text)
    "response.refusal.delta" -> build_text_delta(Refusal)
    "response.function_call_arguments.delta" -> build_delta(Arguments)
    "response.completed" -> at(["response"], build_response("completed"))
    "response.incomplete" -> at(["response"], build_response("incomplete"))
    "response.failed" -> at(["response"], build_failure())
    "error" -> build_problem()
    "response.content_part.added"
    | "response.content_part.done"
    | "response.output_text.done"
    | "response.refusal.done"
    | "response.function_call_arguments.done" -> success(Progress)
    _ -> failure(Progress, "supported response event")
  }
}

fn build_added() -> Decoder(Event) {
  use index <- field("output_index", int)
  use header <- field("item", build_header())
  success(Added(index, header))
}

fn build_closed() -> Decoder(Event) {
  use index <- field("output_index", int)
  use item <- field("item", build_item())
  success(Closed(index, item))
}

fn build_text_delta(channel: fn(Int) -> Channel) -> Decoder(Event) {
  use index <- field("content_index", int)
  build_delta(channel(index))
}

fn build_summary_delta() -> Decoder(Event) {
  use index <- field("summary_index", int)
  build_delta(SummaryText(index))
}

fn build_delta(channel: Channel) -> Decoder(Event) {
  use index <- field("output_index", int)
  use id <- field("item_id", string)
  use text <- field("delta", string)
  success(Delta(index, id, channel, text))
}

fn build_header() -> Decoder(Header) {
  use kind <- field("type", string)
  use id <- field("id", string)
  route_header(kind, id)
}

fn route_header(kind: String, id: String) -> Decoder(Header) {
  case kind {
    "reasoning" -> success(SummaryItem(id))
    "message" -> build_message(id)
    "function_call" -> build_function(id)
    _ -> failure(Message(""), "supported output item")
  }
}

fn build_message(id: String) -> Decoder(Header) {
  use role <- field("role", string)
  case role {
    "assistant" -> success(Message(id))
    _ -> failure(Message(""), "assistant output role")
  }
}

fn build_function(id: String) -> Decoder(Header) {
  use call <- field("call_id", string)
  use name <- field("name", string)
  success(Function(id, call, name))
}

fn build_item() -> Decoder(Item) {
  use header <- then(build_header())
  use status <- optional_field("status", None, optional(string))
  use parts <- then(build_parts(header))
  use sealed <- optional_field("encrypted_content", None, optional(string))
  success(Item(header, status, parts, sealed))
}

fn build_parts(header: Header) -> Decoder(List(Part)) {
  case header {
    SummaryItem(_) -> at(["summary"], list(build_summary()))
    Message(_) -> at(["content"], list(build_part()))
    Function(..) -> build_input()
  }
}

fn build_summary() -> Decoder(Part) {
  use kind <- field("type", string)
  case kind {
    "summary_text" -> map(at(["text"], string), Summary)
    _ -> failure(Summary(""), "reasoning summary text")
  }
}

fn build_input() -> Decoder(List(Part)) {
  use arguments <- field("arguments", string)
  success([Input(arguments)])
}

fn build_part() -> Decoder(Part) {
  use kind <- field("type", string)
  route_part(kind)
}

fn route_part(kind: String) -> Decoder(Part) {
  case kind {
    "output_text" -> map(at(["text"], string), Words)
    "refusal" -> map(at(["refusal"], string), Refused)
    _ -> failure(Words(""), "supported output content")
  }
}

fn build_response(expected: String) -> Decoder(Event) {
  use id <- field("id", string)
  use status <- field("status", string)
  use output <- field("output", list(build_item()))
  use counts <- field("usage", build_counts())
  use finish <- then(build_finish(status, expected))
  success(Finished(Response(id, output, counts, finish)))
}

fn build_finish(status: String, expected: String) -> Decoder(Finish) {
  case status, expected {
    "completed", "completed" -> success(Complete)
    "incomplete", "incomplete" ->
      map(at(["incomplete_details", "reason"], optional(string)), Interrupted)
    _, _ -> failure(Complete, "matching terminal status")
  }
}

fn build_counts() -> Decoder(Counts) {
  use input <- field("input_tokens", int)
  use output <- field("output_tokens", int)
  use #(written, cached) <- optional_field(
    "input_tokens_details",
    #(0, 0),
    build_cache(),
  )
  success(Counts(input, output, written, cached))
}

fn build_cache() -> Decoder(#(Int, Int)) {
  use written <- optional_field("cache_write_tokens", 0, int)
  use cached <- optional_field("cached_tokens", 0, int)
  success(#(written, cached))
}

fn build_problem() -> Decoder(Event) {
  use code <- optional_field("code", None, optional(string))
  use message <- field("message", string)
  success(Problem(code, message))
}

fn build_failure() -> Decoder(Event) {
  use id <- field("id", string)
  use status <- field("status", string)
  use code <- then(at(["error", "code"], string))
  use message <- then(at(["error", "message"], string))
  case status {
    "failed" -> success(Failed(id, code, message))
    _ -> failure(Progress, "failed response")
  }
}
