//// Persist the neutral matching inputs and the final typed outcome only.
//// Transport headers, model options, private deltas and services stay local.

import dream_agent/failure.{type ProviderFailure, ScriptExhausted}
import dream_agent/internal/provider/value.{build_json_decoder}
import dream_agent/internal/recorder/problem.{build_failure, failure_to_json}
import dream_agent/message.{
  type AssistantPart, type Message, AssistantMessage, build_decoder, build_json,
}
import dream_agent/provider.{
  type ModelRequest, type ModelResponse, type ProviderState, type RateCounter,
  type RateObservation, type StopReason, type ToolDefinition, ContextFull,
  EndOfTurn, MemoryToolDefinition, ModelRefused, ModelResponse,
  OutputTokensReached, PausedByProvider, ProviderState, RateCounter,
  RateObservation, ResponseIncomplete, SchemaEnforcementFailed,
  StopSequenceReached, StrictToolDefinition, ToolDefinition, ToolUseRequested,
}
import dream_agent/usage.{type Usage, Usage}
import dream_json/json_decoders.{nullable_field_decoder}
import gleam/dynamic/decode.{
  type Decoder, at, failure, field, list, map, optional, optional_field, success,
  then,
}
import gleam/json.{
  type DecodeError, type Json, array, nullable, object, parse_bits, to_string,
}
import gleam/time/timestamp.{
  type Timestamp, from_unix_seconds_and_nanoseconds,
  to_unix_seconds_and_nanoseconds,
}

pub type Reply =
  Result(ModelResponse, ProviderFailure)

pub type Entry {
  Entry(messages: List(Message), tools: List(ToolDefinition), reply: Reply)
}

pub fn create_entry(request: ModelRequest, reply: Reply) -> Entry {
  Entry(request.messages, request.tools, reply)
}

pub fn serialize_entries(entries: List(Entry)) -> String {
  object([#("exchanges", array(entries, entry_to_json))]) |> to_string
}

pub fn deserialize_entries(
  bytes: BitArray,
) -> Result(List(Entry), DecodeError) {
  parse_bits(bytes, at(["exchanges"], list(build_entry())))
}

pub fn tool_to_json(tool: ToolDefinition) -> Json {
  object([
    #("name", json.string(tool.name)),
    #("description", json.string(tool.description)),
    #("input", tool.input),
    ..get_options(tool)
  ])
}

fn entry_to_json(entry: Entry) -> Json {
  object([
    #("messages", array(entry.messages, build_json)),
    #("tools", array(entry.tools, tool_to_json)),
    #("outcome", reply_to_json(entry.reply)),
  ])
}

fn build_entry() -> Decoder(Entry) {
  use messages <- field("messages", list(build_decoder()))
  use tools <- field("tools", list(build_tool()))
  use reply <- field("outcome", build_reply())
  success(Entry(messages, tools, reply))
}

fn get_options(tool: ToolDefinition) {
  case tool {
    StrictToolDefinition(..) -> [#("strict", json.bool(True))]
    ToolDefinition(..) -> [#("strict", json.bool(False))]
    MemoryToolDefinition(..) -> [
      #("strict", json.bool(False)),
      #("memory", json.bool(True)),
    ]
  }
}

fn build_tool() -> Decoder(ToolDefinition) {
  use name <- field("name", decode.string)
  use description <- field("description", decode.string)
  use input <- field("input", build_json_decoder())
  use strict <- field("strict", decode.bool)
  use memory <- optional_field("memory", False, decode.bool)
  parse_definition(strict, memory, name, description, input)
}

fn parse_definition(strict, memory, name, description, input) {
  case strict, memory {
    True, True ->
      failure(
        ToolDefinition(name, description, input),
        "incompatible tool modes",
      )
    True, False -> success(StrictToolDefinition(name, description, input))
    False, False -> success(ToolDefinition(name, description, input))
    False, True -> success(MemoryToolDefinition(name, description, input))
  }
}

fn reply_to_json(reply: Reply) -> Json {
  case reply {
    Ok(response) ->
      object([
        #("type", json.string("response")),
        #("value", response_to_json(response)),
      ])
    Error(reason) ->
      object([
        #("type", json.string("failure")),
        #("value", failure_to_json(reason)),
      ])
  }
}

fn build_reply() -> Decoder(Reply) {
  field("type", decode.string, route_reply)
}

fn route_reply(kind: String) -> Decoder(Reply) {
  case kind {
    "response" -> map(at(["value"], build_response()), Ok)
    "failure" -> map(at(["value"], build_failure()), Error)
    _ -> failure(Error(ScriptExhausted), "recorded outcome type")
  }
}

fn response_to_json(response: ModelResponse) -> Json {
  object([
    #("message_id", json.string(response.message_id)),
    #("message", build_json(AssistantMessage(response.parts))),
    #("stop", stop_to_json(response.stop)),
    #("usage", usage_to_json(response.usage)),
    #("state", nullable(response.state, state_to_json)),
    #("rate_observation", nullable(response.rate_observation, rate_to_json)),
  ])
}

fn build_response() -> Decoder(ModelResponse) {
  use id <- field("message_id", decode.string)
  use parts <- field("message", then(build_decoder(), require_assistant))
  use stop <- field("stop", build_stop())
  use usage <- field("usage", build_usage())
  use state <- nullable_field_decoder("state", build_state())
  use rate <- nullable_field_decoder("rate_observation", build_rate())
  success(ModelResponse(id, parts, stop, usage, state, rate))
}

fn require_assistant(message: Message) -> Decoder(List(AssistantPart)) {
  case message {
    AssistantMessage(parts) -> success(parts)
    _ -> failure([], "assistant response")
  }
}

fn usage_to_json(usage: Usage) -> Json {
  object([
    #("input_tokens", json.int(usage.input_tokens)),
    #("output_tokens", json.int(usage.output_tokens)),
    #("cache_write_tokens", json.int(usage.cache_write_tokens)),
    #("cache_read_tokens", json.int(usage.cache_read_tokens)),
    #("requests", json.int(usage.requests)),
    #("tool_uses", json.int(usage.tool_uses)),
  ])
}

fn build_usage() -> Decoder(Usage) {
  use input <- field("input_tokens", decode.int)
  use output <- field("output_tokens", decode.int)
  use written <- field("cache_write_tokens", decode.int)
  use read <- field("cache_read_tokens", decode.int)
  use requests <- field("requests", decode.int)
  use tools <- field("tool_uses", decode.int)
  success(Usage(input, output, written, read, requests, tools))
}

fn state_to_json(state: ProviderState) -> Json {
  object([
    #("provider", json.string(state.provider)),
    #("cache_key", json.string(state.cache_key)),
    #("response_id", json.string(state.response_id)),
    #("sources", array(state.sources, json.string)),
  ])
}

fn build_state() -> Decoder(ProviderState) {
  use provider <- field("provider", decode.string)
  use key <- field("cache_key", decode.string)
  use id <- field("response_id", decode.string)
  use sources <- field("sources", list(decode.string))
  success(ProviderState(provider, key, id, sources))
}

fn rate_to_json(rate: RateObservation) -> Json {
  object([
    #("scope", json.string(rate.scope)),
    #("observed_at", time_to_json(rate.observed_at)),
    #("counters", array(rate.counters, counter_to_json)),
  ])
}

fn build_rate() -> Decoder(RateObservation) {
  use scope <- field("scope", decode.string)
  use observed <- field("observed_at", build_time())
  use counters <- field("counters", list(build_counter()))
  success(RateObservation(scope, observed, counters))
}

fn counter_to_json(counter: RateCounter) -> Json {
  object([
    #("unit", json.string(counter.unit)),
    #("remaining", nullable(counter.remaining, json.int)),
    #("reset_at", nullable(counter.reset_at, time_to_json)),
  ])
}

fn build_counter() -> Decoder(RateCounter) {
  use unit <- field("unit", decode.string)
  use remaining <- nullable_field_decoder("remaining", decode.int)
  use reset <- nullable_field_decoder("reset_at", build_time())
  success(RateCounter(unit, remaining, reset))
}

fn time_to_json(time: Timestamp) -> Json {
  let #(seconds, nanoseconds) = to_unix_seconds_and_nanoseconds(time)
  object([
    #("seconds", json.int(seconds)),
    #("nanoseconds", json.int(nanoseconds)),
  ])
}

fn build_time() -> Decoder(Timestamp) {
  use seconds <- field("seconds", decode.int)
  use nanoseconds <- field("nanoseconds", decode.int)
  success(from_unix_seconds_and_nanoseconds(seconds:, nanoseconds:))
}

fn stop_to_json(stop: StopReason) -> Json {
  case stop {
    EndOfTurn -> build_stop_tag("end_of_turn")
    StopSequenceReached -> build_stop_tag("stop_sequence")
    ToolUseRequested -> build_stop_tag("tool_use")
    OutputTokensReached -> build_stop_tag("output_tokens")
    ModelRefused -> build_stop_tag("refused")
    ContextFull -> build_stop_tag("context_full")
    PausedByProvider -> build_stop_tag("paused")
    SchemaEnforcementFailed -> build_stop_tag("schema_failed")
    ResponseIncomplete(reason) ->
      object([
        #("type", json.string("incomplete")),
        #("reason", nullable(reason, json.string)),
      ])
  }
}

fn build_stop_tag(name: String) -> Json {
  object([#("type", json.string(name))])
}

fn build_stop() -> Decoder(StopReason) {
  field("type", decode.string, route_stop)
}

fn route_stop(name: String) -> Decoder(StopReason) {
  case name {
    "end_of_turn" -> success(EndOfTurn)
    "stop_sequence" -> success(StopSequenceReached)
    "tool_use" -> success(ToolUseRequested)
    "output_tokens" -> success(OutputTokensReached)
    "refused" -> success(ModelRefused)
    "context_full" -> success(ContextFull)
    "paused" -> success(PausedByProvider)
    "schema_failed" -> success(SchemaEnforcementFailed)
    "incomplete" ->
      map(at(["reason"], optional(decode.string)), ResponseIncomplete)
    _ -> failure(EndOfTurn, "recorded stop reason")
  }
}
