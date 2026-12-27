//// Prepare private requests and read streamed Messages responses. This module
//// performs no network operation and grants no authority to invoke a tool.

import dream_agent/failure.{
  type ProviderFailure, InvalidProviderData, InvalidRequest, StateMismatch,
  UnsupportedContext, UnsupportedOutput,
}
import dream_agent/history.{
  type Entry, type History, type Source, Derived, PrivateItem, Reply, Sourced,
  get_entries, get_messages, get_sources,
}
import dream_agent/internal/anthropic/binding.{Direct, get_provider_name}
import dream_agent/internal/anthropic/request.{
  serialize_body, serialize_context, serialize_followup, serialize_summary,
}
import dream_agent/internal/anthropic/response.{
  type State, apply_event, create_state,
}
import dream_agent/internal/provider/value.{build_object_decoder}
import dream_agent/message.{
  type Message, type ProviderData, create_provider_data, get_provider_payload,
}
import dream_agent/provider.{
  type EventStream, type Model, type ModelEvent, type ModelRequest,
  type ModelResponse, Model, ModelOptions, ModelRequest, apply_chunk,
  create_event_stream, get_stream_result,
}
import gleam/dynamic/decode.{
  type Decoder, failure, field, int, list, string, success, then,
}
import gleam/erlang/process.{type Subject}
import gleam/json.{
  type Json, bool, int as json_int, object, parse, preprocessed_array,
  string as json_string, to_string,
}
import gleam/list.{append, map as map_list, reverse}
import gleam/option.{type Option, None, Some}
import gleam/result.{map, map_error, try}

/// Choose when Anthropic may start clearing old tool interactions.
pub type ClearingTrigger {
  /// Require a positive input token threshold.
  InputTokens(count: Int)
  /// Require a positive tool use threshold.
  ToolUses(count: Int)
  /// Omit the trigger and follow the provider's current threshold.
  ProviderDefault
}

/// Choose how many recent tool interactions are protected.
pub type ToolRetention {
  /// Keep this positive number of recent tool calls and their results.
  KeepRecent(count: Int)
  /// Explicitly delegate the protected suffix to the provider.
  ProviderRetention
}

/// Decide when savings justify disrupting a cached prompt.
pub type MinimumSavings {
  /// Skip the minimum savings check.
  NoMinimum
  /// Require a positive number of input tokens to be freed.
  ClearAtLeast(tokens: Int)
}

/// Decide whether removing a tool result also removes its arguments.
pub type ToolInputs {
  /// Retain arguments for cleared results.
  KeepInputs
  /// Clear the corresponding arguments.
  ClearInputs
}

/// Direct Messages tool clearing. This policy never edits the local journal.
pub opaque type ToolClearing {
  /// Carry the selected counts, input policy and protected tool names.
  ToolClearing(
    trigger: ClearingTrigger,
    retention: ToolRetention,
    savings: MinimumSavings,
    inputs: ToolInputs,
    protected: List(String),
  )
}

/// One provider observation. A context edit changes no local history or usage.
pub type ContextEdit {
  /// The server cleared thinking blocks.
  ClearedThinking(turns: Int, input_tokens: Int)
  /// The server cleared tool interactions.
  ClearedTools(calls: Int, input_tokens: Int)
}

/// A summary is a private derived item. Persist its source chain and the
/// complete usage report independently of whether the summary remains readable.
pub type CompactionReceipt {
  /// The response ID never grants access to a summary.
  CompactionReceipt(id: String, entry: Entry, usage: Json)
}

/// Anthropic rejects structured reply formats on summary calls.
pub type SummarySchema {
  /// Return UnsupportedOutput if the prepared turn includes a format.
  RejectSchema
  /// Omit the format from this summary only. Keep other settings intact.
  OmitSchemaForSummary
}

/// Select how the caller will receive the separate summary.
pub type SummaryDelivery {
  /// Pass the complete response to parse_compaction.
  BufferedSummary
  /// The caller assembles the provider events into the complete response.
  StreamedSummary
}

/// Private request for the direct Messages API. Store source provenance
/// separately. Never use the request body as a public progress message.
pub type CompactionRequest {
  /// The beta header accompanies the request and its subsequent continuations.
  CompactionRequest(header: #(String, String), body: String)
}

/// A private streaming body with its required beta header.
pub type Continuation {
  /// Supply the header with this body on every use.
  Continuation(header: #(String, String), body: String)
}

/// A private streamed response bound to one request and its diagnostic subject.
pub opaque type ResponseStream {
  /// Retain both the framing state and the Messages decoder.
  ResponseStream(stream: EventStream(State, ModelResponse))
}

type EditFields =
  List(#(String, Json))

/// Select a Messages model by its provider ID. Choose a model that supports
/// the requested effort and input types.
///
/// ### Encode a private Messages request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/anthropic_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{create_anthropic_model, serialize_request}
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/message.{UserMessage, UserText}
/// import dream_agent/provider.{
///   type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
/// }
/// import gleam/option.{None}
///
/// pub fn anthropic_request(
///   model_id: String,
///   effort: Effort,
///   tokens: Int,
/// ) -> Result(String, ProviderFailure) {
///   ModelRequest(
///     reference: "first",
///     model: create_anthropic_model(model_id),
///     instructions: [StableInstructions("Translate into Italian.")],
///     tools: [],
///     messages: [UserMessage([UserText("Good morning")])],
///     output: None,
///     effort:,
///     max_output_tokens: tokens,
///     cache: NoCache,
///     context: ServerContext(False, False),
///     state: None,
///     cache_key: "example",
///   )
///   |> serialize_request
/// }
/// ```
pub fn create_anthropic_model(id: String) -> Model {
  Model(get_provider_name(Direct), id, ModelOptions([]))
}

/// Encode the streaming request body using the supplied output budget.
/// Pass only authorized history. This body contains private content.
/// Unsupported options and mismatched tool results fail locally.
///
/// ### Encode a private Messages request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/anthropic_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{create_anthropic_model, serialize_request}
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/message.{UserMessage, UserText}
/// import dream_agent/provider.{
///   type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
/// }
/// import gleam/option.{None}
///
/// pub fn anthropic_request(
///   model_id: String,
///   effort: Effort,
///   tokens: Int,
/// ) -> Result(String, ProviderFailure) {
///   ModelRequest(
///     reference: "first",
///     model: create_anthropic_model(model_id),
///     instructions: [StableInstructions("Translate into Italian.")],
///     tools: [],
///     messages: [UserMessage([UserText("Good morning")])],
///     output: None,
///     effort:,
///     max_output_tokens: tokens,
///     cache: NoCache,
///     context: ServerContext(False, False),
///     state: None,
///     cache_key: "example",
///   )
///   |> serialize_request
/// }
/// ```
pub fn serialize_request(
  request: ModelRequest,
) -> Result(String, ProviderFailure) {
  serialize_body(request, Direct)
}

/// Begin a response. Only trusted code should receive the unchecked deltas.
///
/// ### Read one streamed Messages response <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/streamed_message.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{
///   apply_response_chunk, create_response_stream, get_response,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/provider.{type ModelEvent, type ModelResponse}
/// import gleam/erlang/process.{type Subject}
/// import gleam/list.{try_fold}
/// import gleam/result.{try}
///
/// pub fn streamed_message(
///   chunks: List(BitArray),
///   events: Subject(ModelEvent),
/// ) -> Result(ModelResponse, ProviderFailure) {
///   let initial = create_response_stream(events:)
///   use final <- try(try_fold(chunks, initial, apply_response_chunk))
///   get_response(final)
/// }
/// ```
pub fn create_response_stream(
  events events: Subject(ModelEvent),
) -> ResponseStream {
  ResponseStream(create_event_stream(
    create_state(events, Direct),
    handle: apply_event,
  ))
}

/// Supply one transport fragment. Events may cross any byte boundary.
///
/// ### Read one streamed Messages response <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/streamed_message.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{
///   apply_response_chunk, create_response_stream, get_response,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/provider.{type ModelEvent, type ModelResponse}
/// import gleam/erlang/process.{type Subject}
/// import gleam/list.{try_fold}
/// import gleam/result.{try}
///
/// pub fn streamed_message(
///   chunks: List(BitArray),
///   events: Subject(ModelEvent),
/// ) -> Result(ModelResponse, ProviderFailure) {
///   let initial = create_response_stream(events:)
///   use final <- try(try_fold(chunks, initial, apply_response_chunk))
///   get_response(final)
/// }
/// ```
pub fn apply_response_chunk(
  stream: ResponseStream,
  bytes: BitArray,
) -> Result(ResponseStream, ProviderFailure) {
  map(apply_chunk(stream.stream, bytes), ResponseStream)
}

/// Read the final response after a clean transport close. A provider stop
/// can preserve usable text even when no tool proposal is safe to invoke.
///
/// ### Read one streamed Messages response <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/streamed_message.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{
///   apply_response_chunk, create_response_stream, get_response,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/provider.{type ModelEvent, type ModelResponse}
/// import gleam/erlang/process.{type Subject}
/// import gleam/list.{try_fold}
/// import gleam/result.{try}
///
/// pub fn streamed_message(
///   chunks: List(BitArray),
///   events: Subject(ModelEvent),
/// ) -> Result(ModelResponse, ProviderFailure) {
///   let initial = create_response_stream(events:)
///   use final <- try(try_fold(chunks, initial, apply_response_chunk))
///   get_response(final)
/// }
/// ```
pub fn get_response(
  stream: ResponseStream,
) -> Result(ModelResponse, ProviderFailure) {
  get_stream_result(stream.stream)
}

/// Read an on-demand summary for the exact input supplied to the provider.
///
/// ### Read private context updates <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/context_receipt.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{
///   type CompactionReceipt, type ContextEdit, parse_compaction,
///   parse_context_edits,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/history.{type History, type Source}
///
/// pub fn read_summary(
///   body: String,
///   original: History,
///   source: Source,
/// ) -> Result(CompactionReceipt, ProviderFailure) {
///   parse_compaction(body, from: original, at: source)
/// }
///
/// pub fn read_edits(
///   context: String,
/// ) -> Result(List(ContextEdit), ProviderFailure) {
///   parse_context_edits(context)
/// }
/// ```
pub fn parse_compaction(
  body: String,
  from history: History,
  at source: Source,
) -> Result(CompactionReceipt, ProviderFailure) {
  use #(id, block, usage) <- try(
    parse(body, build_summary_decoder()) |> map_error(InvalidProviderData),
  )
  let origin = Derived(source, get_sources(history))
  let data =
    create_provider_data(
      provider: "anthropic",
      kind: "compaction",
      payload: block,
    )
  let entry = Reply(origin, [Sourced(origin, PrivateItem(data))])
  Ok(CompactionReceipt(id, entry, usage))
}

/// Read the context_management object of a subsequent provider response.
///
/// ### Read private context updates <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/context_receipt.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{
///   type CompactionReceipt, type ContextEdit, parse_compaction,
///   parse_context_edits,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/history.{type History, type Source}
///
/// pub fn read_summary(
///   body: String,
///   original: History,
///   source: Source,
/// ) -> Result(CompactionReceipt, ProviderFailure) {
///   parse_compaction(body, from: original, at: source)
/// }
///
/// pub fn read_edits(
///   context: String,
/// ) -> Result(List(ContextEdit), ProviderFailure) {
///   parse_context_edits(context)
/// }
/// ```
pub fn parse_context_edits(
  body: String,
) -> Result(List(ContextEdit), ProviderFailure) {
  parse(body, build_context_decoder()) |> map_error(InvalidProviderData)
}

/// Bind the signed first entry to an already authorized continuation.
///
/// ### Continue from authorized history <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/continue_summary.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{type Continuation, serialize_continuation}
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/history.{type History}
/// import dream_agent/message.{type Message}
/// import dream_agent/provider.{type ModelRequest}
///
/// pub fn continue_summary(
///   history: History,
///   prepare: fn(List(Message)) -> ModelRequest,
/// ) -> Result(Continuation, ProviderFailure) {
///   serialize_continuation(history, prepare)
/// }
/// ```
pub fn serialize_continuation(
  history: History,
  prepare: fn(List(Message)) -> ModelRequest,
) -> Result(Continuation, ProviderFailure) {
  use #(request, block) <- try(load_followup(history, prepare))
  use body <- try(serialize_followup(request, block))
  Ok(Continuation(#("anthropic-beta", "compact-2026-09-04"), body))
}

/// Select tool clearing for one request. No clearing policy is installed globally.
///
/// ### Protect a tool during clearing <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/edited_messages.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{
///   type ClearingTrigger, type Continuation, type MinimumSavings, type ToolInputs,
///   type ToolRetention, add_protected_tool, create_tool_clearing,
///   serialize_edited_request,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/provider.{type ModelRequest}
///
/// pub fn edited_messages(
///   input: ModelRequest,
///   trigger: ClearingTrigger,
///   keep: ToolRetention,
///   savings: MinimumSavings,
///   inputs: ToolInputs,
///   protected: String,
/// ) -> Result(Continuation, ProviderFailure) {
///   let policy =
///     create_tool_clearing(trigger, keep, savings, inputs)
///     |> add_protected_tool(protected)
///   serialize_edited_request(input, policy)
/// }
/// ```
pub fn create_tool_clearing(
  trigger: ClearingTrigger,
  retention: ToolRetention,
  savings: MinimumSavings,
  inputs: ToolInputs,
) -> ToolClearing {
  ToolClearing(trigger, retention, savings, inputs, [])
}

/// Protect a provider-facing tool name. This grants no permission to call it.
///
/// ### Protect a tool during clearing <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/edited_messages.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{
///   type ClearingTrigger, type Continuation, type MinimumSavings, type ToolInputs,
///   type ToolRetention, add_protected_tool, create_tool_clearing,
///   serialize_edited_request,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/provider.{type ModelRequest}
///
/// pub fn edited_messages(
///   input: ModelRequest,
///   trigger: ClearingTrigger,
///   keep: ToolRetention,
///   savings: MinimumSavings,
///   inputs: ToolInputs,
///   protected: String,
/// ) -> Result(Continuation, ProviderFailure) {
///   let policy =
///     create_tool_clearing(trigger, keep, savings, inputs)
///     |> add_protected_tool(protected)
///   serialize_edited_request(input, policy)
/// }
/// ```
pub fn add_protected_tool(policy: ToolClearing, name: String) -> ToolClearing {
  ToolClearing(..policy, protected: [name, ..policy.protected])
}

/// Build a private streamed request for a model with context editing enabled.
/// The harness sends the returned beta header together with the body.
///
/// ### Protect a tool during clearing <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/edited_messages.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{
///   type ClearingTrigger, type Continuation, type MinimumSavings, type ToolInputs,
///   type ToolRetention, add_protected_tool, create_tool_clearing,
///   serialize_edited_request,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/provider.{type ModelRequest}
///
/// pub fn edited_messages(
///   input: ModelRequest,
///   trigger: ClearingTrigger,
///   keep: ToolRetention,
///   savings: MinimumSavings,
///   inputs: ToolInputs,
///   protected: String,
/// ) -> Result(Continuation, ProviderFailure) {
///   let policy =
///     create_tool_clearing(trigger, keep, savings, inputs)
///     |> add_protected_tool(protected)
///   serialize_edited_request(input, policy)
/// }
/// ```
pub fn serialize_edited_request(
  request: ModelRequest,
  policy: ToolClearing,
) -> Result(Continuation, ProviderFailure) {
  build_edited_request(request, [], policy)
}

/// Require a currently authorized signed summary before editing later results.
/// Summary creation and result clearing must be separate provider requests.
///
/// ### Clear results after a signed summary <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/edited_continuation.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{
///   type Continuation, type ToolClearing, serialize_edited_continuation,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/history.{type History}
/// import dream_agent/message.{type Message}
/// import dream_agent/provider.{type ModelRequest}
///
/// pub fn edited_continuation(
///   view: History,
///   prepare: fn(List(Message)) -> ModelRequest,
///   policy: ToolClearing,
/// ) -> Result(Continuation, ProviderFailure) {
///   serialize_edited_continuation(view, prepare, policy)
/// }
/// ```
pub fn serialize_edited_continuation(
  history: History,
  prepare: fn(List(Message)) -> ModelRequest,
  policy: ToolClearing,
) -> Result(Continuation, ProviderFailure) {
  use #(request, block) <- try(load_followup(history, prepare))
  build_edited_request(request, [block], policy)
}

/// Prepare a separate summary using the current authorized view. Preserve
/// the model, tools, instructions, effort and caller-supplied token setting.
/// Verify model support before dispatch. Bind the reply to this exact view.
///
/// ### Prepare an on-demand summary <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/request_summary.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/anthropic.{
///   type CompactionRequest, type SummaryDelivery, type SummarySchema,
///   serialize_compaction,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/history.{type History}
/// import dream_agent/message.{type Message}
/// import dream_agent/provider.{type ModelRequest}
///
/// pub fn request_summary(
///   view: History,
///   prepare: fn(List(Message)) -> ModelRequest,
///   delivery: SummaryDelivery,
///   schema: SummarySchema,
/// ) -> Result(CompactionRequest, ProviderFailure) {
///   serialize_compaction(view, prepare, delivery:, schema:)
/// }
/// ```
pub fn serialize_compaction(
  history: History,
  prepare: fn(List(Message)) -> ModelRequest,
  delivery delivery: SummaryDelivery,
  schema schema: SummarySchema,
) -> Result(CompactionRequest, ProviderFailure) {
  use #(previous, messages) <- try(load_summary_input(history))
  let request = prepare(messages)
  case request.messages == messages {
    False -> Error(StateMismatch)
    True -> build_summary_request(request, previous, delivery, schema)
  }
}

fn load_followup(
  history: History,
  prepare: fn(List(Message)) -> ModelRequest,
) -> Result(#(ModelRequest, Json), ProviderFailure) {
  use #(block, messages) <- try(load_summary(
    get_entries(history),
    get_messages(history),
  ))
  let request = prepare(messages)
  case request.messages == messages {
    False -> Error(StateMismatch)
    True -> Ok(#(request, block))
  }
}

fn build_edited_request(
  request: ModelRequest,
  previous: List(Json),
  policy: ToolClearing,
) -> Result(Continuation, ProviderFailure) {
  use edit <- try(build_clearing(policy))
  use body <- try(serialize_context(request, previous, edit))
  Ok(Continuation(build_context_header(previous), body))
}

fn load_summary_input(
  history: History,
) -> Result(#(List(Json), List(Message)), ProviderFailure) {
  let entries = get_entries(history)
  let messages = get_messages(history)
  case entries {
    [Reply(Derived(_, _), [Sourced(_, PrivateItem(_))]), ..] -> {
      use #(block, rest) <- try(load_summary(entries, messages))
      Ok(#([block], rest))
    }
    _ -> Ok(#([], messages))
  }
}

fn build_summary_request(
  request: ModelRequest,
  previous: List(Json),
  delivery: SummaryDelivery,
  schema: SummarySchema,
) -> Result(CompactionRequest, ProviderFailure) {
  use prepared <- try(apply_summary_schema(request, schema))
  use body <- try(serialize_summary(
    prepared,
    delivery == StreamedSummary,
    previous,
  ))
  Ok(CompactionRequest(#("anthropic-beta", "compact-2026-09-04"), body))
}

fn apply_summary_schema(
  request: ModelRequest,
  schema: SummarySchema,
) -> Result(ModelRequest, ProviderFailure) {
  case request.output, schema {
    Some(_), RejectSchema -> Error(InvalidRequest(UnsupportedOutput))
    _, _ -> Ok(ModelRequest(..request, output: None))
  }
}

fn load_summary(
  entries: List(Entry),
  messages: List(Message),
) -> Result(#(Json, List(Message)), ProviderFailure) {
  case entries, messages {
    [
      Reply(
        Derived(source, inputs),
        [Sourced(Derived(other, dependencies), PrivateItem(data))],
      ),
      ..
    ],
      [_, ..rest]
      if source == other && inputs == dependencies
    -> build_continuation(data, rest)
    _, _ -> Error(StateMismatch)
  }
}

fn load_block(
  stored: Option(#(String, Json)),
) -> Result(Json, ProviderFailure) {
  case stored {
    Some(#("compaction", value)) ->
      parse(to_string(value), build_compaction_decoder())
      |> map_error(InvalidProviderData)
    _ -> Error(StateMismatch)
  }
}

fn build_continuation(
  data: ProviderData,
  rest: List(Message),
) -> Result(#(Json, List(Message)), ProviderFailure) {
  use block <- try(load_block(get_provider_payload(data, for: "anthropic")))
  Ok(#(block, rest))
}

fn build_summary_decoder() -> Decoder(#(String, Json, Json)) {
  use id <- field("id", string)
  use _ <- field("type", build_literal("message"))
  use _ <- field("role", build_literal("assistant"))
  use _ <- field("stop_reason", build_literal("compaction"))
  use usage <- field("usage", build_object_decoder())
  use parts <- field("content", list(build_compaction_decoder()))
  case parts {
    [block] -> success(#(id, block, usage))
    _ -> failure(#("", object([]), object([])), "a compaction response")
  }
}

fn build_compaction_decoder() -> Decoder(Json) {
  use _ <- field("type", build_literal("compaction"))
  use _ <- field("content", string)
  use _ <- field("signature", string)
  build_object_decoder()
}

fn build_literal(expected: String) -> Decoder(String) {
  use value <- then(string)
  case value == expected {
    True -> success(value)
    False -> failure("", expected)
  }
}

fn build_context_decoder() -> Decoder(List(ContextEdit)) {
  use edits <- field("applied_edits", list(build_edit_decoder()))
  success(edits)
}

fn build_edit_decoder() -> Decoder(ContextEdit) {
  use kind <- field("type", string)
  use tokens <- field("cleared_input_tokens", int)
  build_report(kind, tokens)
}

fn build_report(kind: String, tokens: Int) -> Decoder(ContextEdit) {
  case kind {
    "clear_thinking_20251015" -> build_turns(tokens)
    "clear_tool_uses_20250919" -> build_calls(tokens)
    _ -> failure(ClearedTools(0, 0), "a recognized context edit")
  }
}

fn build_turns(tokens: Int) -> Decoder(ContextEdit) {
  use turns <- field("cleared_thinking_turns", int)
  success(ClearedThinking(turns, tokens))
}

fn build_calls(tokens: Int) -> Decoder(ContextEdit) {
  use calls <- field("cleared_tool_uses", int)
  success(ClearedTools(calls, tokens))
}

fn build_trigger(
  trigger: ClearingTrigger,
) -> Result(EditFields, ProviderFailure) {
  case trigger {
    ProviderDefault -> Ok([])
    InputTokens(count) -> build_count("trigger", "input_tokens", count)
    ToolUses(count) -> build_count("trigger", "tool_uses", count)
  }
}

fn build_retention(
  retention: ToolRetention,
) -> Result(EditFields, ProviderFailure) {
  case retention {
    ProviderRetention -> Ok([])
    KeepRecent(count) -> build_count("keep", "tool_uses", count)
  }
}

fn build_count(
  field_name: String,
  unit: String,
  count: Int,
) -> Result(EditFields, ProviderFailure) {
  case count > 0 {
    True -> Ok([#(field_name, build_quantity(unit, count))])
    False -> Error(InvalidRequest(UnsupportedContext))
  }
}

fn build_quantity(unit: String, count: Int) -> Json {
  object([#("type", json_string(unit)), #("value", json_int(count))])
}

fn build_savings(
  savings: MinimumSavings,
) -> Result(EditFields, ProviderFailure) {
  case savings {
    NoMinimum -> Ok([])
    ClearAtLeast(tokens) ->
      build_count("clear_at_least", "input_tokens", tokens)
  }
}

fn build_protected(names: List(String)) -> EditFields {
  case names {
    [] -> []
    _ -> [
      #(
        "exclude_tools",
        preprocessed_array(map_list(reverse(names), json_string)),
      ),
    ]
  }
}

fn build_clearing(policy: ToolClearing) -> Result(Json, ProviderFailure) {
  use trigger <- try(build_trigger(policy.trigger))
  use retention <- try(build_retention(policy.retention))
  use savings <- try(build_savings(policy.savings))
  let fields =
    trigger
    |> append(retention)
    |> append(savings)
    |> append(build_protected(policy.protected))
  Ok(
    object([
      #("type", json_string("clear_tool_uses_20250919")),
      #("clear_tool_inputs", bool(policy.inputs == ClearInputs)),
      ..fields
    ]),
  )
}

fn build_context_header(previous: List(Json)) -> #(String, String) {
  case previous {
    [] -> #("anthropic-beta", "context-management-2025-06-27")
    _ -> #("anthropic-beta", "compact-2026-09-04,context-management-2025-06-27")
  }
}
