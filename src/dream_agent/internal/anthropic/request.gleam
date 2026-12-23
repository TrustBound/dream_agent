//// Translate the streamed Messages request in memory. Join adjacent user
//// content after results and check every client tool binding before sending.

import dream_agent/failure.{
  type ProviderFailure, InvalidRequest, ProviderMismatch, StateMismatch,
  UnsupportedCache, UnsupportedContext, UnsupportedModelOptions,
}
import dream_agent/internal/anthropic/binding.{provider_name}
import dream_agent/internal/anthropic/content.{
  assistant_to_block, build_text, result_to_block, user_to_block,
}
import dream_agent/internal/provider/correlation.{
  type Pending, apply_results, get_calls, require_complete,
}
import dream_agent/message.{
  type AssistantPart, type Message, type ToolResult, type UserPart,
  AssistantMessage, ToolResultMessage, UserMessage,
}
import dream_agent/provider.{
  type Effort, type InstructionBlock, type ModelRequest, type ToolDefinition,
  CurrentInstructions, HighEffort, LowEffort, MaximumEffort, MediumEffort,
  ModelOptions, NoCache, ServerContext, StableInstructions, StrictToolDefinition,
  ToolDefinition,
}
import gleam/dict.{new}
import gleam/json.{
  type Json, array, bool, int, object, preprocessed_array, string, to_string,
}
import gleam/list.{append, flatten, partition, reverse, try_fold, try_map}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

type Transcript {
  Transcript(
    messages: List(Json),
    user_blocks: List(List(Json)),
    pending: Pending,
  )
}

pub fn serialize_body(
  request: ModelRequest,
) -> Result(String, ProviderFailure) {
  use _ <- try(validate_request(request))
  use transcript <- try(try_fold(
    request.messages,
    Transcript([], [], new()),
    apply_message,
  ))
  use _ <- try(require_complete(transcript.pending))
  let messages = reverse(add_user_message(transcript))
  let fields = [
    #("model", string(request.model.id)),
    #("max_tokens", int(request.max_output_tokens)),
    #("stream", bool(True)),
    #("output_config", build_output_config(request.effort, request.output)),
    ..build_fields(request.tools, request.instructions, messages)
  ]
  Ok(to_string(object(fields)))
}

fn validate_request(request: ModelRequest) -> Result(Nil, ProviderFailure) {
  case request.model.provider == provider_name {
    False -> Error(ProviderMismatch)
    True -> validate_settings(request)
  }
}

fn validate_settings(request: ModelRequest) -> Result(Nil, ProviderFailure) {
  case request.state, request.model.options, request.cache, request.context {
    Some(_), _, _, _ -> Error(StateMismatch)
    _, ModelOptions([_, ..]), _, _ ->
      Error(InvalidRequest(UnsupportedModelOptions))
    _, _, NoCache, ServerContext(False, False) -> Ok(Nil)
    _, _, NoCache, _ -> Error(InvalidRequest(UnsupportedContext))
    _, _, _, _ -> Error(InvalidRequest(UnsupportedCache))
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
  tools: List(ToolDefinition),
  instructions: List(InstructionBlock),
  messages: List(Json),
) -> List(#(String, Json)) {
  [#("messages", preprocessed_array(messages))]
  |> add_instructions(instructions)
  |> add_tools(tools)
}

fn add_tools(
  fields: List(#(String, Json)),
  tools: List(ToolDefinition),
) -> List(#(String, Json)) {
  case tools {
    [] -> fields
    _ -> [#("tools", array(tools, tool_to_json)), ..fields]
  }
}

fn tool_to_json(tool: ToolDefinition) -> Json {
  let settings = case tool {
    ToolDefinition(..) -> []
    StrictToolDefinition(..) -> [#("strict", bool(True))]
  }
  object([
    #("name", string(tool.name)),
    #("description", string(tool.description)),
    #("input_schema", tool.input),
    ..settings
  ])
}

fn add_instructions(
  fields: List(#(String, Json)),
  instructions: List(InstructionBlock),
) -> List(#(String, Json)) {
  case instructions {
    [] -> fields
    _ -> [#("system", build_system(instructions)), ..fields]
  }
}

fn build_system(instructions: List(InstructionBlock)) -> Json {
  let #(stable, current) = partition(instructions, is_stable)
  array(append(stable, current), instruction_to_json)
}

fn is_stable(block: InstructionBlock) -> Bool {
  case block {
    StableInstructions(_) -> True
    CurrentInstructions(_) -> False
  }
}

fn instruction_to_json(block: InstructionBlock) -> Json {
  case block {
    StableInstructions(text) | CurrentInstructions(text) -> build_text(text)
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
  use blocks <- try(try_map(parts, assistant_to_block))
  use pending <- try(get_calls(parts))
  Ok(Transcript(
    [create_message("assistant", blocks), ..add_user_message(transcript)],
    [],
    pending,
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
