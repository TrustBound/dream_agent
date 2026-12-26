//// Encode Converse text and client tools. Check the typed feature profile
//// and reject incompatible requests before signing or opening a connection.

import dream_agent/failure.{
  type ProviderFailure, InvalidRequest, StateMismatch, UnsupportedCache,
  UnsupportedContext, UnsupportedDocument, UnsupportedImage,
  UnsupportedModelOptions, UnsupportedOutput, UnsupportedProviderItem,
  UnsupportedReasoning, UnsupportedTools,
}
import dream_agent/internal/provider/correlation.{
  type Pending, apply_results, get_calls, require_complete,
}
import dream_agent/internal/provider/prompt.{is_stable, serialize_notice}
import dream_agent/message.{
  type AssistantPart, type Message, type ResultPart, type ToolOutcome,
  type ToolResult, type UserPart, AssistantMessage, AssistantText, Cancelled,
  Denied, Failed, Notice, OutcomeUnknown, ProviderItem, Reasoning,
  ResultDocument, ResultImage, ResultText, Succeeded, ToolResultMessage, ToolUse,
  UserDocument, UserImage, UserMessage, UserText,
}
import dream_agent/provider.{
  type CachePolicy, type InstructionBlock, type ModelRequest,
  type ToolDefinition, CurrentInstructions, LongCache, MemoryToolDefinition,
  ModelOptions, NoCache, ServerContext, ShortCache, StableInstructions,
  StrictToolDefinition, ToolDefinition,
}
import gleam/bit_array.{from_string}
import gleam/dict.{new}
import gleam/json.{
  type Json, bool, int, object, preprocessed_array, string, to_string,
}
import gleam/list.{
  any, append, flatten, map, partition, reverse, try_fold, try_map,
}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

pub type Support {
  Support(tools: Bool, strict: Bool, checkpoints: Bool, structured: Bool)
}

type Fields =
  List(#(String, Json))

type Transcript {
  Transcript(messages: List(Json), blocks: List(List(Json)), pending: Pending)
}

pub fn serialize_body(
  request: ModelRequest,
  extra: Fields,
) -> Result(BitArray, ProviderFailure) {
  use transcript <- try(try_fold(
    request.messages,
    Transcript([], [], new()),
    apply_message,
  ))
  use Nil <- try(require_complete(transcript.pending))
  let messages = reverse(add_input(transcript))
  let parameters = object([#("maxTokens", int(request.max_output_tokens))])
  let body =
    [
      #("messages", preprocessed_array(messages)),
      #("inferenceConfig", parameters),
    ]
    |> add_instructions(request.instructions, request.cache)
    |> add_tools(request.tools, request.cache)
    |> add_output(request.output)
    |> add_fields(extra)
  Ok(from_string(to_string(object(reverse(body)))))
}

pub fn validate_request(
  request: ModelRequest,
  support: Support,
) -> Result(Nil, ProviderFailure) {
  case request.state, request.model.options, request.context {
    Some(_), _, _ -> Error(StateMismatch)
    _, ModelOptions([_, ..]), _ ->
      Error(InvalidRequest(UnsupportedModelOptions))
    _, _, ServerContext(False, False) -> validate_features(request, support)
    _, _, _ -> Error(InvalidRequest(UnsupportedContext))
  }
}

fn validate_features(
  request: ModelRequest,
  support: Support,
) -> Result(Nil, ProviderFailure) {
  case request.tools, request.output, request.cache {
    [_, ..], _, _ if !support.tools -> Error(InvalidRequest(UnsupportedTools))
    _, Some(_), _ if !support.structured ->
      Error(InvalidRequest(UnsupportedOutput))
    _, _, ShortCache | _, _, LongCache if !support.checkpoints ->
      Error(InvalidRequest(UnsupportedCache))
    _, _, _ -> validate_tools(request, support)
  }
}

fn validate_tools(
  request: ModelRequest,
  support: Support,
) -> Result(Nil, ProviderFailure) {
  case support.tools, support.strict {
    False, _ -> validate_tool_support(any(request.messages, has_tool))
    True, False -> validate_tool_support(any(request.tools, is_strict))
    True, True -> Ok(Nil)
  }
}

fn has_tool(message: Message) -> Bool {
  case message {
    UserMessage(_) -> False
    ToolResultMessage(_) -> True
    AssistantMessage(parts) -> any(parts, is_call)
  }
}

fn is_call(part: AssistantPart) -> Bool {
  case part {
    ToolUse(..) -> True
    _ -> False
  }
}

fn validate_tool_support(found: Bool) -> Result(Nil, ProviderFailure) {
  case found {
    True -> Error(InvalidRequest(UnsupportedTools))
    False -> Ok(Nil)
  }
}

fn is_strict(tool: ToolDefinition) -> Bool {
  case tool {
    ToolDefinition(..) | MemoryToolDefinition(..) -> False
    StrictToolDefinition(..) -> True
  }
}

fn add_instructions(
  fields: Fields,
  instructions: List(InstructionBlock),
  cache: CachePolicy,
) -> Fields {
  case instructions {
    [] -> fields
    _ -> [#("system", build_system(instructions, cache)), ..fields]
  }
}

fn build_system(
  instructions: List(InstructionBlock),
  cache: CachePolicy,
) -> Json {
  let #(stable, current) = partition(instructions, is_stable)
  let prefix = add_checkpoint(map(stable, build_instruction), cache)
  preprocessed_array(append(prefix, map(current, build_instruction)))
}

fn build_instruction(instruction: InstructionBlock) -> Json {
  case instruction {
    StableInstructions(text) | CurrentInstructions(text) -> build_text(text)
  }
}

fn add_checkpoint(values: List(Json), cache: CachePolicy) -> List(Json) {
  case values, cache {
    [], _ | _, NoCache -> values
    _, _ ->
      append(values, [
        object([#("cachePoint", object([#("type", string("default"))]))]),
      ])
  }
}

fn add_tools(
  fields: Fields,
  tools: List(ToolDefinition),
  cache: CachePolicy,
) -> Fields {
  case tools {
    [] -> fields
    _ -> {
      let definitions = add_checkpoint(map(tools, build_tool), cache)
      [
        #("toolConfig", object([#("tools", preprocessed_array(definitions))])),
        ..fields
      ]
    }
  }
}

fn build_tool(tool: ToolDefinition) -> Json {
  let attributes = case is_strict(tool) {
    True -> [#("strict", bool(True))]
    False -> []
  }
  let spec =
    object([
      #("name", string(tool.name)),
      #("description", string(tool.description)),
      #("inputSchema", object([#("json", tool.input)])),
      ..attributes
    ])
  object([#("toolSpec", spec)])
}

fn add_output(fields: Fields, output: Option(Json)) -> Fields {
  case output {
    None -> fields
    Some(schema) -> {
      let spec = object([#("schema", string(to_string(schema)))])
      let format =
        object([
          #("type", string("json_schema")),
          #("structure", object([#("jsonSchema", spec)])),
        ])
      [#("outputConfig", object([#("textFormat", format)])), ..fields]
    }
  }
}

fn add_fields(fields: Fields, extra: Fields) -> Fields {
  case extra {
    [] -> fields
    _ -> [#("additionalModelRequestFields", object(extra)), ..fields]
  }
}

fn apply_message(
  transcript: Transcript,
  message: Message,
) -> Result(Transcript, ProviderFailure) {
  case message {
    UserMessage(parts) -> add_user(transcript, parts)
    AssistantMessage(parts) -> add_assistant(transcript, parts)
    ToolResultMessage(results) -> add_results(transcript, results)
  }
}

fn add_user(
  transcript: Transcript,
  parts: List(UserPart),
) -> Result(Transcript, ProviderFailure) {
  use Nil <- try(require_complete(transcript.pending))
  use blocks <- try(try_map(parts, build_user_block))
  Ok(Transcript(..transcript, blocks: [blocks, ..transcript.blocks]))
}

fn add_assistant(
  transcript: Transcript,
  parts: List(AssistantPart),
) -> Result(Transcript, ProviderFailure) {
  use Nil <- try(require_complete(transcript.pending))
  use pending <- try(get_calls(parts))
  use blocks <- try(try_map(parts, build_assistant_block))
  Ok(Transcript(
    [build_message("assistant", blocks), ..add_input(transcript)],
    [],
    pending,
  ))
}

fn add_results(
  transcript: Transcript,
  results: List(ToolResult),
) -> Result(Transcript, ProviderFailure) {
  use pending <- try(apply_results(transcript.pending, results))
  use blocks <- try(try_map(results, build_result))
  Ok(Transcript(..transcript, pending:, blocks: [blocks, ..transcript.blocks]))
}

fn add_input(transcript: Transcript) -> List(Json) {
  case transcript.blocks {
    [] -> transcript.messages
    blocks -> [
      build_message("user", flatten(reverse(blocks))),
      ..transcript.messages
    ]
  }
}

fn build_message(role: String, parts: List(Json)) -> Json {
  object([#("role", string(role)), #("content", preprocessed_array(parts))])
}

fn build_text(text: String) -> Json {
  object([#("text", string(text))])
}

fn build_user_block(part: UserPart) -> Result(Json, ProviderFailure) {
  case part {
    UserText(text) -> Ok(build_text(text))
    UserImage(..) -> Error(InvalidRequest(UnsupportedImage))
    UserDocument(..) -> Error(InvalidRequest(UnsupportedDocument))
    Notice(from, text) -> Ok(build_text(serialize_notice(from, text)))
  }
}

fn build_assistant_block(part: AssistantPart) -> Result(Json, ProviderFailure) {
  case part {
    AssistantText(text) -> Ok(build_text(text))
    Reasoning(..) -> Error(InvalidRequest(UnsupportedReasoning))
    ProviderItem(_) -> Error(InvalidRequest(UnsupportedProviderItem))
    ToolUse(id, name, input) -> Ok(build_call(id, name, input))
  }
}

fn build_call(id: String, name: String, input: Json) -> Json {
  let call =
    object([
      #("toolUseId", string(id)),
      #("name", string(name)),
      #("input", input),
    ])
  object([#("toolUse", call)])
}

fn build_result(result: ToolResult) -> Result(Json, ProviderFailure) {
  use parts <- try(try_map(result.parts, build_result_block))
  let #(status, content) = build_content(result.outcome, parts)
  let value =
    object([
      #("toolUseId", string(result.call_id)),
      #("content", preprocessed_array(content)),
      #("status", string(status)),
    ])
  Ok(object([#("toolResult", value)]))
}

fn build_content(
  outcome: ToolOutcome,
  parts: List(Json),
) -> #(String, List(Json)) {
  case outcome {
    Succeeded -> #("success", parts)
    Failed -> #("error", parts)
    Denied(..) -> #("error", [build_text("Tool call denied."), ..parts])
    Cancelled(..) -> #("error", [build_text("Tool call cancelled."), ..parts])
    OutcomeUnknown -> #("error", [
      build_text("Outcome unknown. The action may have taken effect."),
      ..parts
    ])
  }
}

fn build_result_block(part: ResultPart) -> Result(Json, ProviderFailure) {
  case part {
    ResultText(text) -> Ok(build_text(text))
    ResultImage(..) -> Error(InvalidRequest(UnsupportedImage))
    ResultDocument(..) -> Error(InvalidRequest(UnsupportedDocument))
  }
}
