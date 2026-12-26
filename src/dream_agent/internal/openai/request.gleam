//// Translate an ordered, authorized journal to Responses input items.

import dream_agent/failure.{
  type ProviderFailure, InvalidRequest, ProviderMismatch, StateMismatch,
  UnsupportedCache, UnsupportedContext, UnsupportedModelOptions,
}
import dream_agent/internal/openai/binding.{provider_name}
import dream_agent/internal/openai/content.{
  assistant_to_item, build_input, build_message, result_to_item,
}
import dream_agent/internal/provider/correlation.{
  type Pending, apply_results, build_calls, get_calls, require_complete,
}
import dream_agent/message.{
  type AssistantPart, type Message, type ToolResult, type UserPart,
  AssistantMessage, ToolResultMessage, UserMessage,
}
import dream_agent/provider.{
  type Effort, type InstructionBlock, type ModelRequest, type ProviderState,
  type ToolDefinition, CurrentInstructions, HighEffort, LongCache, LowEffort,
  MaximumEffort, MediumEffort, MemoryToolDefinition, ModelOptions, NoCache,
  ProviderState, ServerContext, ShortCache, StableInstructions,
  StrictToolDefinition, ToolDefinition,
}
import gleam/dict.{new}
import gleam/json.{
  type Json, array, bool, int, object, preprocessed_array, string, to_string,
}
import gleam/list.{
  append, contains, flatten, map, reverse, split_while, try_fold, try_map,
}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

pub type Context {
  Private
  First
  Follow(sources: List(String), calls: List(#(String, String)))
}

type Start {
  Start(fields: List(#(String, Json)), pending: Pending)
}

type Transcript {
  Transcript(
    reversed: List(List(Json)),
    pending: Pending,
    detail: Option(String),
  )
}

pub fn serialize_body(
  request: ModelRequest,
  context: Context,
  detail: Option(String),
  enabled: Bool,
) -> Result(String, ProviderFailure) {
  use Nil <- try(validate_settings(request))
  use start <- try(build_start(request, context))
  use #(instructions, cache) <- try(build_cache_input(request, enabled))
  use complete <- try(try_fold(
    request.messages,
    Transcript([instructions], start.pending, detail),
    apply_message,
  ))
  use Nil <- try(require_complete(complete.pending))
  let input = flatten(reverse(complete.reversed))
  let fields = [
    #("model", string(request.model.id)),
    #("stream", bool(True)),
    #("max_output_tokens", int(request.max_output_tokens)),
    #(
      "reasoning",
      object([#("effort", string(effort_to_string(request.effort)))]),
    ),
    #("input", preprocessed_array(input)),
    ..append(start.fields, cache)
  ]
  fields
  |> add_tools(request.tools)
  |> add_output(request.output)
  |> object
  |> to_string
  |> Ok
}

pub fn get_sources(
  request: ModelRequest,
  context: Context,
  added: List(String),
) -> Result(List(String), ProviderFailure) {
  use Nil <- try(validate_settings(request))
  use _start <- try(build_start(request, context))
  use current <- try(validate_sources(added))
  build_sources(context, current)
}

fn build_sources(
  context: Context,
  current: List(String),
) -> Result(List(String), ProviderFailure) {
  case context {
    Private -> Error(StateMismatch)
    First -> Ok(current)
    Follow(previous, _) -> Ok(append(previous, current))
  }
}

fn validate_sources(
  sources: List(String),
) -> Result(List(String), ProviderFailure) {
  case sources, contains(sources, "") {
    [], _ | _, True -> Error(StateMismatch)
    _, False -> Ok(sources)
  }
}

fn validate_settings(request: ModelRequest) -> Result(Nil, ProviderFailure) {
  case
    request.model.provider == provider_name,
    request.model.options,
    request.context
  {
    False, _, _ -> Error(ProviderMismatch)
    True, ModelOptions([_, ..]), _ ->
      Error(InvalidRequest(UnsupportedModelOptions))
    True, _, ServerContext(False, False) -> Ok(Nil)
    True, _, _ -> Error(InvalidRequest(UnsupportedContext))
  }
}

fn build_cache_input(request: ModelRequest, enabled: Bool) {
  case request.cache, enabled, request.cache_key {
    NoCache, _, _ -> Ok(#(map(request.instructions, instruction_to_item), []))
    _, False, _ | _, _, "" -> Error(InvalidRequest(UnsupportedCache))
    ShortCache, True, _ ->
      Ok(#(
        map(request.instructions, instruction_to_item),
        build_options(request.cache_key, "implicit", "30m"),
      ))
    LongCache, True, _ -> build_explicit_input(request)
  }
}

fn build_options(scope, mode, lifetime) {
  [
    #("prompt_cache_key", string(scope)),
    #(
      "prompt_cache_options",
      object([#("mode", string(mode)), #("ttl", string(lifetime))]),
    ),
  ]
}

fn build_explicit_input(request: ModelRequest) {
  let #(stable, current) = split_while(request.instructions, is_stable)
  case reverse(stable) {
    [] -> Error(InvalidRequest(UnsupportedCache))
    [last, ..earlier] ->
      build_marked_input(earlier, last, current, request.cache_key)
  }
}

fn is_stable(block: InstructionBlock) -> Bool {
  case block {
    StableInstructions(_) -> True
    CurrentInstructions(_) -> False
  }
}

fn build_marked_input(earlier, last, current, scope) {
  let prefix = reverse([build_mark(last), ..map(earlier, instruction_to_item)])
  let items = append(prefix, map(current, instruction_to_item))
  Ok(#(items, build_options(scope, "explicit", "12h")))
}

fn build_mark(block: InstructionBlock) -> Json {
  let content =
    object([
      #("type", string("input_text")),
      #("text", string(block.text)),
      #("prompt_cache_breakpoint", object([#("mode", string("explicit"))])),
    ])
  build_message("developer", preprocessed_array([content]))
}

fn build_start(
  request: ModelRequest,
  context: Context,
) -> Result(Start, ProviderFailure) {
  case context, request.state {
    Private, None ->
      Ok(Start(
        [
          #("store", bool(False)),
          #("include", array(["reasoning.encrypted_content"], string)),
        ],
        new(),
      ))
    First, None -> Ok(Start([#("store", bool(True))], new()))
    Follow(sources, calls), Some(previous) ->
      build_continuation(previous, request.cache_key, sources, calls)
    _, _ -> Error(StateMismatch)
  }
}

fn build_continuation(
  previous: ProviderState,
  scope: String,
  sources: List(String),
  calls: List(#(String, String)),
) -> Result(Start, ProviderFailure) {
  use checked <- try(validate_sources(sources))
  case previous.response_id {
    "" -> Error(StateMismatch)
    _ -> match_reference(previous, scope, checked, calls)
  }
}

fn match_reference(
  previous: ProviderState,
  scope: String,
  sources: List(String),
  calls: List(#(String, String)),
) -> Result(Start, ProviderFailure) {
  case
    previous
    == ProviderState(provider_name, scope, previous.response_id, sources)
  {
    False -> Error(StateMismatch)
    True -> {
      use pending <- try(build_calls(calls))
      Ok(Start(
        [
          #("store", bool(True)),
          #("previous_response_id", string(previous.response_id)),
        ],
        pending,
      ))
    }
  }
}

fn apply_message(
  transcript: Transcript,
  message: Message,
) -> Result(Transcript, ProviderFailure) {
  case message {
    UserMessage(parts) -> add_input(transcript, parts)
    AssistantMessage(parts) -> add_reply(transcript, parts)
    ToolResultMessage(results) -> add_observations(transcript, results)
  }
}

fn add_input(
  transcript: Transcript,
  parts: List(UserPart),
) -> Result(Transcript, ProviderFailure) {
  use Nil <- try(require_complete(transcript.pending))
  use input <- try(build_input(parts, transcript.detail))
  Ok(add_items(transcript, [input], transcript.pending))
}

fn add_reply(
  transcript: Transcript,
  parts: List(AssistantPart),
) -> Result(Transcript, ProviderFailure) {
  use Nil <- try(require_complete(transcript.pending))
  use pending <- try(get_calls(parts))
  use items <- try(try_map(parts, assistant_to_item))
  Ok(add_items(transcript, items, pending))
}

fn add_observations(
  transcript: Transcript,
  results: List(ToolResult),
) -> Result(Transcript, ProviderFailure) {
  use pending <- try(apply_results(transcript.pending, results))
  use items <- try(try_map(results, result_to_item(_, transcript.detail)))
  Ok(add_items(transcript, items, pending))
}

fn add_items(
  transcript: Transcript,
  items: List(Json),
  pending: Pending,
) -> Transcript {
  Transcript([items, ..transcript.reversed], pending, transcript.detail)
}

fn instruction_to_item(block: InstructionBlock) -> Json {
  case block {
    StableInstructions(text) | CurrentInstructions(text) ->
      build_message("developer", string(text))
  }
}

fn effort_to_string(effort: Effort) -> String {
  case effort {
    LowEffort -> "low"
    MediumEffort -> "medium"
    HighEffort -> "high"
    MaximumEffort -> "max"
  }
}

fn add_tools(
  fields: List(#(String, Json)),
  tools: List(ToolDefinition),
) -> List(#(String, Json)) {
  case tools {
    [] -> fields
    _ -> append(fields, [#("tools", array(tools, tool_to_json))])
  }
}

fn tool_to_json(tool: ToolDefinition) -> Json {
  let strict = case tool {
    ToolDefinition(..) | MemoryToolDefinition(..) -> False
    StrictToolDefinition(..) -> True
  }
  object([
    #("type", string("function")),
    #("name", string(tool.name)),
    #("description", string(tool.description)),
    #("parameters", tool.input),
    #("strict", bool(strict)),
  ])
}

fn add_output(
  fields: List(#(String, Json)),
  output: Option(Json),
) -> List(#(String, Json)) {
  case output {
    None -> fields
    Some(schema) -> {
      let format =
        object([
          #("type", string("json_schema")),
          #("name", string("response")),
          #("schema", schema),
        ])
      append(fields, [#("text", object([#("format", format)]))])
    }
  }
}
