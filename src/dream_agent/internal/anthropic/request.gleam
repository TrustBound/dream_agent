//// Translate the streamed Messages request in memory. Join adjacent user
//// content after results and check every client tool binding before sending.

import dream_agent/failure.{
  type ProviderFailure, InvalidRequest, ProviderMismatch, StateMismatch,
  UnsupportedContext, UnsupportedModelOptions, UnsupportedTools,
}
import dream_agent/internal/anthropic/binding.{
  type Endpoint, Bedrock, Direct, get_provider_name,
}
import dream_agent/internal/anthropic/content.{
  assistant_to_block, build_text_block, result_to_block, user_to_block,
}
import dream_agent/internal/provider/correlation.{
  type Pending, apply_results, get_calls, require_complete,
}
import dream_agent/internal/provider/prompt.{is_stable}
import dream_agent/message.{
  type AssistantPart, type Message, type ToolResult, type UserPart,
  AssistantMessage, ToolResultMessage, UserMessage,
}
import dream_agent/provider.{
  type CachePolicy, type Effort, type InstructionBlock, type ModelRequest,
  type ToolDefinition, CurrentInstructions, HighEffort, LongCache, LowEffort,
  MaximumEffort, MediumEffort, MemoryToolDefinition, ModelOptions, NoCache,
  ServerContext, ShortCache, StableInstructions, StrictToolDefinition,
  ToolDefinition,
}
import gleam/dict.{new}
import gleam/json.{
  type Json, bool, int, object, preprocessed_array, string, to_string,
}
import gleam/list.{
  all, append, flatten, map, partition, reverse, try_fold, try_map,
}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

type Transcript {
  Transcript(
    messages: List(Json),
    user_blocks: List(List(Json)),
    pending: Pending,
    endpoint: Endpoint,
  )
}

type Fields =
  List(#(String, Json))

pub fn serialize_body(
  request: ModelRequest,
  endpoint: Endpoint,
) -> Result(String, ProviderFailure) {
  build_body(request, endpoint, [], build_parameters(request, endpoint))
}

pub fn serialize_followup(
  request: ModelRequest,
  block: Json,
) -> Result(String, ProviderFailure) {
  build_body(
    request,
    Direct,
    build_summary_messages([block]),
    build_parameters(request, Direct),
  )
}

/// Attach explicit edits only to direct Messages turns. A signed summary
/// replaces its prior transcript only after the caller reauthorizes it.
pub fn serialize_context(
  request: ModelRequest,
  previous: List(Json),
  edit: Json,
) -> Result(String, ProviderFailure) {
  let management = object([#("edits", preprocessed_array([edit]))])
  let parameters = [
    #("context_management", management),
    ..build_parameters(request, Direct)
  ]
  build_body(request, Direct, build_summary_messages(previous), parameters)
}

pub fn serialize_summary(
  request: ModelRequest,
  stream: Bool,
  previous: List(Json),
) -> Result(String, ProviderFailure) {
  let parameters = [
    #("model", string(request.model.id)),
    #("max_tokens", int(request.max_output_tokens)),
    #("stream", bool(stream)),
    #("compaction", object([#("type", string("summarize"))])),
  ]
  build_body(request, Direct, build_summary_messages(previous), parameters)
}

fn build_summary_messages(previous: List(Json)) -> List(Json) {
  case previous {
    [] -> []
    blocks -> [create_message("assistant", blocks)]
  }
}

fn build_body(
  request: ModelRequest,
  endpoint: Endpoint,
  prefix: List(Json),
  parameters: Fields,
) -> Result(String, ProviderFailure) {
  use _ <- try(validate_request(request, endpoint))
  use Nil <- try(check_memory_tools(request.tools))
  use transcript <- try(try_fold(
    request.messages,
    Transcript([], [], new(), endpoint),
    apply_message,
  ))
  use _ <- try(require_complete(transcript.pending))
  let messages = append(prefix, reverse(add_user_message(transcript)))
  let checkpoint = build_checkpoint(request.cache, endpoint)
  let fields = [
    #("output_config", build_output_config(request.effort, request.output)),
    ..build_fields(request, messages, checkpoint)
  ]
  let prefix = append(parameters, get_automatic(endpoint, checkpoint))
  Ok(to_string(object(append(prefix, fields))))
}

fn build_parameters(request: ModelRequest, endpoint: Endpoint) -> Fields {
  let tokens = #("max_tokens", int(request.max_output_tokens))
  case endpoint {
    Direct -> [
      #("model", string(request.model.id)),
      tokens,
      #("stream", bool(True)),
    ]
    Bedrock -> [#("anthropic_version", string("bedrock-2023-05-31")), tokens]
  }
}

fn validate_request(
  request: ModelRequest,
  endpoint: Endpoint,
) -> Result(Nil, ProviderFailure) {
  case request.model.provider == get_provider_name(endpoint) {
    False -> Error(ProviderMismatch)
    True -> validate_settings(request)
  }
}

fn validate_settings(request: ModelRequest) -> Result(Nil, ProviderFailure) {
  case request.state, request.model.options, request.context {
    Some(_), _, _ -> Error(StateMismatch)
    _, ModelOptions([_, ..]), _ ->
      Error(InvalidRequest(UnsupportedModelOptions))
    _, _, ServerContext(False, False) -> Ok(Nil)
    _, _, _ -> Error(InvalidRequest(UnsupportedContext))
  }
}

fn get_automatic(endpoint: Endpoint, checkpoint: Fields) -> Fields {
  case endpoint {
    Direct -> checkpoint
    Bedrock -> []
  }
}

fn build_output_config(effort: Effort, output: Option(Json)) -> Json {
  let setting = #("effort", string(effort_to_string(effort)))
  case output {
    None -> object([setting])
    Some(schema) ->
      object([
        setting,
        #(
          "format",
          object([#("type", string("json_schema")), #("schema", schema)]),
        ),
      ])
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

fn build_fields(
  request: ModelRequest,
  messages: List(Json),
  checkpoint: Fields,
) -> Fields {
  [#("messages", preprocessed_array(messages))]
  |> add_instructions(request.instructions, checkpoint)
  |> add_tools(request.tools, checkpoint)
}

fn add_tools(
  fields: Fields,
  tools: List(ToolDefinition),
  checkpoint: Fields,
) -> Fields {
  case tools {
    [] -> fields
    _ -> [
      #(
        "tools",
        preprocessed_array(build_prefix(tools, checkpoint, build_tool)),
      ),
      ..fields
    ]
  }
}

fn check_memory_tools(tools) {
  case all(tools, has_valid_name) {
    True -> Ok(Nil)
    False -> Error(InvalidRequest(UnsupportedTools))
  }
}

fn has_valid_name(tool) -> Bool {
  case tool {
    MemoryToolDefinition(name, ..) -> name == "memory"
    _ -> True
  }
}

fn build_tool(tool: ToolDefinition, checkpoint: Fields) -> Json {
  case tool {
    MemoryToolDefinition(..) ->
      object([
        #("type", string("memory_20250818")),
        #("name", string(tool.name)),
        ..checkpoint
      ])
    ToolDefinition(..) -> build_function(tool, checkpoint)
    StrictToolDefinition(..) ->
      build_function(tool, [#("strict", bool(True)), ..checkpoint])
  }
}

fn build_function(tool: ToolDefinition, settings: Fields) {
  object([
    #("name", string(tool.name)),
    #("description", string(tool.description)),
    #("input_schema", tool.input),
    ..settings
  ])
}

fn add_instructions(
  fields: Fields,
  instructions: List(InstructionBlock),
  checkpoint: Fields,
) -> Fields {
  case instructions {
    [] -> fields
    _ -> [#("system", build_system(instructions, checkpoint)), ..fields]
  }
}

fn build_system(
  instructions: List(InstructionBlock),
  checkpoint: Fields,
) -> Json {
  let #(stable, current) = partition(instructions, is_stable)
  let prefix = build_prefix(stable, checkpoint, build_instruction)
  preprocessed_array(append(prefix, map(current, build_instruction(_, []))))
}

// Only the last item in a reusable prefix gets a checkpoint. Never put one
// on the changing suffix, a user message or an empty section.
fn build_prefix(
  items: List(item),
  checkpoint: Fields,
  encode: fn(item, Fields) -> Json,
) -> List(Json) {
  case reverse(items) {
    [] -> []
    [last, ..rest] ->
      reverse([encode(last, checkpoint), ..map(rest, encode(_, []))])
  }
}

fn build_checkpoint(cache: CachePolicy, endpoint: Endpoint) -> Fields {
  case cache, endpoint {
    NoCache, _ -> []
    _, Bedrock -> build_mark([])
    ShortCache, Direct -> build_mark([#("ttl", string("5m"))])
    LongCache, Direct -> build_mark([#("ttl", string("1h"))])
  }
}

fn build_mark(lifetime: Fields) -> Fields {
  [#("cache_control", object([#("type", string("ephemeral")), ..lifetime]))]
}

fn build_instruction(block: InstructionBlock, checkpoint: Fields) -> Json {
  case block {
    StableInstructions(text) | CurrentInstructions(text) ->
      build_text_block(text, checkpoint)
  }
}

fn apply_message(
  transcript: Transcript,
  message: Message,
) -> Result(Transcript, ProviderFailure) {
  case message {
    ToolResultMessage(results) -> add_results(transcript, results)
    UserMessage(parts) -> apply_input(transcript, parts)
    AssistantMessage(parts) -> add_assistant_message(transcript, parts)
  }
}

fn apply_input(
  transcript: Transcript,
  parts: List(UserPart),
) -> Result(Transcript, ProviderFailure) {
  use _ <- try(require_complete(transcript.pending))
  add_user_blocks(transcript, try_map(parts, user_to_block))
}

fn add_assistant_message(
  transcript: Transcript,
  parts: List(AssistantPart),
) -> Result(Transcript, ProviderFailure) {
  use _ <- try(require_complete(transcript.pending))
  use blocks <- try(try_map(parts, assistant_to_block(_, transcript.endpoint)))
  use pending <- try(get_calls(parts))
  Ok(Transcript(
    [create_message("assistant", blocks), ..add_user_message(transcript)],
    [],
    pending,
    transcript.endpoint,
  ))
}

fn add_results(
  transcript: Transcript,
  results: List(ToolResult),
) -> Result(Transcript, ProviderFailure) {
  use pending <- try(apply_results(transcript.pending, results))
  add_user_blocks(
    Transcript(..transcript, pending:),
    try_map(results, result_to_block),
  )
}

fn add_user_blocks(
  transcript: Transcript,
  encoded: Result(List(Json), ProviderFailure),
) -> Result(Transcript, ProviderFailure) {
  use blocks <- try(encoded)
  let reversed = [blocks, ..transcript.user_blocks]
  Ok(Transcript(..transcript, user_blocks: reversed))
}

fn add_user_message(transcript: Transcript) -> List(Json) {
  case transcript.user_blocks {
    [] -> transcript.messages
    blocks -> [
      create_message("user", flatten(reverse(blocks))),
      ..transcript.messages
    ]
  }
}

fn create_message(role: String, content: List(Json)) -> Json {
  object([#("role", string(role)), #("content", preprocessed_array(content))])
}
