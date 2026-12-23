//// Model messages and their private journal representation. Preserve part order
//// and provider metadata. The harness checks provenance and current access
//// before sending any part to an adapter or revealing content to a user.

import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/internal/provider/value.{build_json_decoder}
import dream_agent/outcome.{MessageInvalid}
import dream_errors.{type Error}
import gleam/bit_array.{base64_decode, base64_encode, bit_size}
import gleam/dynamic/decode.{type Decoder, failure, field, list, success}
import gleam/json.{type DecodeError, type Json, array, object, parse, to_string}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error}

/// One ordered message in the model conversation.
pub type Message {
  /// Input and notices provided by the harness.
  UserMessage(parts: List(UserPart))
  /// Output from a model, including its calls and opaque items.
  AssistantMessage(parts: List(AssistantPart))
  /// Observations correlated with the requesting model calls.
  ToolResultMessage(results: List(ToolResult))
}

/// Input parts distinguish instructions from reports supplied as data.
pub type UserPart {
  /// Text supplied by the user.
  UserText(text: String)
  /// An image with its media type.
  UserImage(media_type: String, data: BitArray)
  /// A named document with its media type.
  UserDocument(media_type: String, name: String, data: BitArray)
  /// Data from a peer, background agent or timer. It conveys no user intent.
  Notice(from: String, text: String)
}

/// Parts must remain in the order emitted by the provider.
pub type AssistantPart {
  /// Text from the assistant, subject to the harness's output checks.
  AssistantText(text: String)
  /// A summary and the provider's private reasoning item.
  Reasoning(summary: String, data: ProviderData)
  /// A provider call ID correlates the response. It does not identify a business action.
  ToolUse(call_id: String, name: String, arguments: Json)
  /// Other private data for the originating adapter.
  ProviderItem(data: ProviderData)
}

/// One response associated with a tool invocation.
pub type ToolResult {
  /// Carry the outcome independently of the returned content.
  ToolResult(
    call_id: String,
    name: String,
    parts: List(ResultPart),
    outcome: ToolOutcome,
  )
}

/// Content returned to the model by a tool.
pub type ResultPart {
  /// A textual observation.
  ResultText(text: String)
  /// An image observation.
  ResultImage(media_type: String, data: BitArray)
  /// A named document observation.
  ResultDocument(media_type: String, name: String, data: BitArray)
}

/// Evidence about tool execution independent of goal achievement.
pub type ToolOutcome {
  /// The tool completed successfully.
  Succeeded
  /// The tool reported failure.
  Failed
  /// The requested operation was refused.
  Denied(by: String, message: String)
  /// Execution was cancelled with an attributed reason.
  Cancelled(by: String, reason: String)
  /// The effect may have occurred. Check its status before acting again.
  OutcomeUnknown
}

/// A private JSON value associated with one provider.
pub opaque type ProviderData {
  /// Preserve the adapter's kind alongside the payload.
  ProviderData(provider: String, kind: String, payload: Json)
}

/// Wrap a provider-specific item without interpreting it.
///
/// ### Read a provider item <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/provider.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/message.{create_provider_data, get_provider_payload}
/// import gleam/json.{type Json, string}
/// import gleam/option.{type Option}
///
/// pub fn provider() -> Option(#(String, Json)) {
///   let data =
///     create_provider_data(
///       provider: "example",
///       kind: "signature",
///       payload: string("abc"),
///     )
///   get_provider_payload(data, for: "example")
/// }
/// ```
pub fn create_provider_data(
  provider provider: String,
  kind kind: String,
  payload payload: Json,
) -> ProviderData {
  ProviderData(provider, kind, payload)
}

/// Return the kind and payload only to a matching adapter. The name is a
/// routing check. The harness must separately authorize the current audience.
///
/// ### Read a provider item <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/provider.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/message.{create_provider_data, get_provider_payload}
/// import gleam/json.{type Json, string}
/// import gleam/option.{type Option}
///
/// pub fn provider() -> Option(#(String, Json)) {
///   let data =
///     create_provider_data(
///       provider: "example",
///       kind: "signature",
///       payload: string("abc"),
///     )
///   get_provider_payload(data, for: "example")
/// }
/// ```
pub fn get_provider_payload(
  data: ProviderData,
  for provider: String,
) -> Option(#(String, Json)) {
  case data.provider == provider {
    True -> Some(#(data.kind, data.payload))
    False -> None
  }
}

/// Encode a message for private storage. JSON payloads are values. Preserve
/// signed bytes as strings within those values. Object key order can change.
///
/// ### Round-trip a message <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/journal.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/message.{
///   type Message, AssistantMessage, AssistantText, ToolUse, deserialize_message,
///   serialize_message,
/// }
/// import dream_errors.{type Error}
/// import gleam/json.{object}
///
/// pub fn journal() -> Result(Message, Error(AgentError)) {
///   AssistantMessage([
///     AssistantText("Checking"),
///     ToolUse("c1", "lookup", object([])),
///   ])
///   |> serialize_message
///   |> deserialize_message
/// }
/// ```
pub fn serialize_message(message: Message) -> String {
  build_json(message) |> to_string
}

/// Read a private journal message. A malformed part fails the whole read.
/// The returned diagnostic belongs in authorized developer tooling.
///
/// ### Round-trip a message <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/journal.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/message.{
///   type Message, AssistantMessage, AssistantText, ToolUse, deserialize_message,
///   serialize_message,
/// }
/// import dream_errors.{type Error}
/// import gleam/json.{object}
///
/// pub fn journal() -> Result(Message, Error(AgentError)) {
///   AssistantMessage([
///     AssistantText("Checking"),
///     ToolUse("c1", "lookup", object([])),
///   ])
///   |> serialize_message
///   |> deserialize_message
/// }
/// ```
pub fn deserialize_message(
  input: String,
) -> Result(Message, Error(AgentError)) {
  parse(input, build_decoder()) |> map_error(message_fault_to_error)
}

/// Embed a neutral message inside a larger JSON document without an extra string layer.
///
/// ### Embed a neutral message inside a fixture <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/embedded_message.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/message.{type Message, build_decoder, build_json}
/// import gleam/dynamic/decode.{at}
/// import gleam/json.{type DecodeError, object, parse, to_string}
///
/// pub fn embedded_message(message: Message) -> Result(Message, DecodeError) {
///   object([#("message", build_json(message))])
///   |> to_string
///   |> parse(at(["message"], build_decoder()))
/// }
/// ```
pub fn build_json(message: Message) -> Json {
  case message {
    UserMessage(parts) ->
      create_item("user", [#("parts", array(parts, user_to_json))])
    AssistantMessage(parts) ->
      create_item("assistant", [#("parts", array(parts, assistant_to_json))])
    ToolResultMessage(results) ->
      create_item("results", [#("results", array(results, result_to_json))])
  }
}

/// Decode a nested neutral message with the same checks as a journal entry.
///
/// ### Embed a neutral message inside a fixture <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/embedded_message.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/message.{type Message, build_decoder, build_json}
/// import gleam/dynamic/decode.{at}
/// import gleam/json.{type DecodeError, object, parse, to_string}
///
/// pub fn embedded_message(message: Message) -> Result(Message, DecodeError) {
///   object([#("message", build_json(message))])
///   |> to_string
///   |> parse(at(["message"], build_decoder()))
/// }
/// ```
pub fn build_decoder() -> Decoder(Message) {
  field("type", decode.string, route_message)
}

fn message_fault_to_error(reason: DecodeError) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, MessageInvalid(reason)))
}

fn create_item(kind: String, fields: List(#(String, Json))) -> Json {
  object([#("type", json.string(kind)), ..fields])
}

fn user_to_json(part: UserPart) -> Json {
  case part {
    UserText(text) -> text_to_json(text)
    UserImage(media, data) -> image_to_json(media, data)
    UserDocument(media, name, data) -> document_to_json(media, name, data)
    Notice(from, text) ->
      create_item("notice", [
        #("from", json.string(from)),
        #("text", json.string(text)),
      ])
  }
}

fn text_to_json(text: String) -> Json {
  create_item("text", [#("text", json.string(text))])
}

fn image_to_json(media: String, data: BitArray) -> Json {
  create_item("image", [
    #("media_type", json.string(media)),
    #("data", bits_to_json(data)),
  ])
}

fn document_to_json(media: String, name: String, data: BitArray) -> Json {
  create_item("document", [
    #("media_type", json.string(media)),
    #("name", json.string(name)),
    #("data", bits_to_json(data)),
  ])
}

fn bits_to_json(data: BitArray) -> Json {
  object([
    #("bits", json.int(bit_size(data))),
    #("base64", json.string(base64_encode(data, True))),
  ])
}

fn assistant_to_json(part: AssistantPart) -> Json {
  case part {
    AssistantText(text) -> text_to_json(text)
    Reasoning(summary, data) ->
      create_item("reasoning", [
        #("summary", json.string(summary)),
        #("data", provider_to_json(data)),
      ])
    ToolUse(call, name, arguments) ->
      create_item("tool_use", [
        #("call_id", json.string(call)),
        #("name", json.string(name)),
        #("arguments", arguments),
      ])
    ProviderItem(data) ->
      create_item("provider", [#("data", provider_to_json(data))])
  }
}

fn provider_to_json(data: ProviderData) -> Json {
  object([
    #("provider", json.string(data.provider)),
    #("kind", json.string(data.kind)),
    #("payload", data.payload),
  ])
}

fn result_to_json(result: ToolResult) -> Json {
  object([
    #("call_id", json.string(result.call_id)),
    #("name", json.string(result.name)),
    #("parts", array(result.parts, part_to_json)),
    #("outcome", outcome_to_json(result.outcome)),
  ])
}

fn part_to_json(part: ResultPart) -> Json {
  case part {
    ResultText(text) -> text_to_json(text)
    ResultImage(media, data) -> image_to_json(media, data)
    ResultDocument(media, name, data) -> document_to_json(media, name, data)
  }
}

fn outcome_to_json(outcome: ToolOutcome) -> Json {
  case outcome {
    Succeeded -> create_item("succeeded", [])
    Failed -> create_item("failed", [])
    Denied(by, message) ->
      create_item("denied", [
        #("by", json.string(by)),
        #("message", json.string(message)),
      ])
    Cancelled(by, reason) ->
      create_item("cancelled", [
        #("by", json.string(by)),
        #("reason", json.string(reason)),
      ])
    OutcomeUnknown -> create_item("unknown", [])
  }
}

fn route_message(kind: String) -> Decoder(Message) {
  case kind {
    "user" -> build_user_value()
    "assistant" -> build_assistant_value()
    "results" -> build_results_value()
    _ -> failure(UserMessage([]), "message type")
  }
}

fn build_user_value() -> Decoder(Message) {
  use parts <- field("parts", list(build_user_decoder()))
  success(UserMessage(parts))
}

fn build_assistant_value() -> Decoder(Message) {
  use parts <- field("parts", list(build_assistant_decoder()))
  success(AssistantMessage(parts))
}

fn build_results_value() -> Decoder(Message) {
  use results <- field("results", list(build_result_decoder()))
  success(ToolResultMessage(results))
}

fn build_user_decoder() -> Decoder(UserPart) {
  field("type", decode.string, route_user)
}

fn route_user(kind: String) -> Decoder(UserPart) {
  case kind {
    "text" -> build_text_decoder(UserText)
    "image" -> build_image_decoder(UserImage)
    "document" -> build_document_decoder(UserDocument)
    "notice" -> build_notice_value()
    _ -> failure(UserText(""), "user part")
  }
}

fn build_notice_value() -> Decoder(UserPart) {
  use from <- field("from", decode.string)
  use text <- field("text", decode.string)
  success(Notice(from, text))
}

fn build_image_decoder(image: fn(String, BitArray) -> part) -> Decoder(part) {
  use media <- field("media_type", decode.string)
  use data <- field("data", build_bits_decoder())
  success(image(media, data))
}

fn build_document_decoder(
  document: fn(String, String, BitArray) -> part,
) -> Decoder(part) {
  use media <- field("media_type", decode.string)
  use name <- field("name", decode.string)
  use data <- field("data", build_bits_decoder())
  success(document(media, name, data))
}

fn build_bits_decoder() -> Decoder(BitArray) {
  use length <- field("bits", decode.int)
  use encoded <- field("base64", decode.string)
  case base64_decode(encoded) {
    Error(Nil) -> failure(<<>>, "base64 data")
    Ok(bytes) -> parse_bits(bytes, length)
  }
}

fn parse_bits(bytes: BitArray, length: Int) -> Decoder(BitArray) {
  let padding = bit_size(bytes) - length
  case bytes {
    <<data:bits-size(length), 0:size(padding)>> if padding < 8 -> success(data)
    _ -> failure(<<>>, "matching bit length and zero padding")
  }
}

fn build_assistant_decoder() -> Decoder(AssistantPart) {
  field("type", decode.string, route_assistant)
}

fn route_assistant(kind: String) -> Decoder(AssistantPart) {
  case kind {
    "text" -> build_text_decoder(AssistantText)
    "tool_use" -> build_tool_use_value()
    "reasoning" -> build_reasoning_value()
    "provider" -> build_provider_value()
    _ -> failure(AssistantText(""), "assistant part")
  }
}

fn build_tool_use_value() -> Decoder(AssistantPart) {
  use call <- field("call_id", decode.string)
  use name <- field("name", decode.string)
  use arguments <- field("arguments", build_json_decoder())
  success(ToolUse(call, name, arguments))
}

fn build_reasoning_value() -> Decoder(AssistantPart) {
  use summary <- field("summary", decode.string)
  use data <- field("data", build_provider_decoder())
  success(Reasoning(summary, data))
}

fn build_provider_value() -> Decoder(AssistantPart) {
  use data <- field("data", build_provider_decoder())
  success(ProviderItem(data))
}

fn build_text_decoder(wrap: fn(String) -> part) -> Decoder(part) {
  use text <- field("text", decode.string)
  success(wrap(text))
}

fn build_provider_decoder() -> Decoder(ProviderData) {
  use provider <- field("provider", decode.string)
  use kind <- field("kind", decode.string)
  use payload <- field("payload", build_json_decoder())
  success(ProviderData(provider, kind, payload))
}

fn build_result_decoder() -> Decoder(ToolResult) {
  use call <- field("call_id", decode.string)
  use name <- field("name", decode.string)
  use parts <- field("parts", list(build_part_decoder()))
  use outcome <- field("outcome", build_outcome_decoder())
  success(ToolResult(call, name, parts, outcome))
}

fn build_part_decoder() -> Decoder(ResultPart) {
  field("type", decode.string, route_part)
}

fn route_part(kind: String) -> Decoder(ResultPart) {
  case kind {
    "text" -> build_text_decoder(ResultText)
    "image" -> build_image_decoder(ResultImage)
    "document" -> build_document_decoder(ResultDocument)
    _ -> failure(ResultText(""), "result part")
  }
}

fn build_outcome_decoder() -> Decoder(ToolOutcome) {
  field("type", decode.string, route_outcome)
}

fn route_outcome(kind: String) -> Decoder(ToolOutcome) {
  case kind {
    "succeeded" -> success(Succeeded)
    "failed" -> success(Failed)
    "unknown" -> success(OutcomeUnknown)
    "denied" -> build_denied_value()
    "cancelled" -> build_cancelled_value()
    _ -> failure(OutcomeUnknown, "tool outcome")
  }
}

fn build_denied_value() -> Decoder(ToolOutcome) {
  use by <- field("by", decode.string)
  use message <- field("message", decode.string)
  success(Denied(by, message))
}

fn build_cancelled_value() -> Decoder(ToolOutcome) {
  use by <- field("by", decode.string)
  use reason <- field("reason", decode.string)
  success(Cancelled(by, reason))
}
