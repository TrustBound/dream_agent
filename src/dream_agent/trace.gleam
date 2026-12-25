//// Build span descriptions for a harness that supplies its own tracing.
//// Scoped work calls an explicit adapter and carries its parent context. Supply
//// only safe operational labels. Never use prompts or arguments as names.

import dream_agent/event.{type ReleasedText, get_text}
import dream_agent/identity.{type RunId, RunId}
import dream_agent/internal/trace/genai_names.{
  agent_name, agent_path, cache_read_tokens, cache_write_tokens, chat,
  cost_microdollars, execute_tool, format_name, input_tokens, invoke_agent,
  operation_name, output_tokens, provider_name, request_model, revision, run_id,
  tool_name,
}
import dream_agent/money.{type Microdollars, microdollars_to_int}
import dream_agent/protection.{type Secrets, remove_secrets}
import dream_agent/provider.{type Model}
import dream_agent/topic.{type MessageId, MessageId}
import dream_agent/usage.{type Usage}
import dream_uuid.{type Uuid, to_string}
import gleam/dict.{type Dict, delete, insert, map_values, new}

import gleam/option.{type Option, None, Some}

/// Control checked content independently from span metadata.
pub type Capture {
  /// Record operation metadata only.
  MetadataOnly
  /// Include text already checked and authorized for this destination.
  CheckedContent
}

/// A tracing adapter supplies its own span handle and context propagation.
pub type Exporter(handle) {
  /// The finish operation receives only success or failure. Never pass the
  /// original error, the raw result or a caught exception to telemetry.
  Exporter(
    start: fn(Option(handle), SpanDescription, Option(String)) -> handle,
    finish: fn(handle, Bool) -> Nil,
  )
}

/// Pass this context to a child worker explicitly.
pub opaque type Trace(handle) {
  /// Use the original exporter's handle type throughout a trace.
  Trace(
    exporter: Exporter(handle),
    parent: Option(handle),
    secrets: Secrets,
    capture: Capture,
  )
}

/// The durable delivery identity is distinct from its publication and run.
pub type DeliveryId {
  /// Use the ID from the authorized delivery record.
  DeliveryId(Uuid)
}

/// An operation to describe before applying the harness's instrumentation.
pub type Operation {
  /// A single agent invocation. An empty name denotes an unnamed agent.
  AgentRun(name: String)
  /// A model call. Only the provider name and model ID become attributes.
  ModelCall(model: Model)
  /// A tool invocation identified by its registered name.
  ToolExecution(name: String)
  /// Link an authorized message without its routing fields or body.
  PublishMessage(message: MessageId)
  /// Trace one subscriber using the same message ID and its own delivery.
  DeliverMessage(message: MessageId, delivery: DeliveryId)
}

/// Typed metadata for a tracing adapter.
pub type Attribute {
  /// An operational identifier, stable label or operation name.
  Label(value: String)
  /// An integer measurement, including exact microdollars.
  Measurement(value: Int)
}

/// Data for an exporter selected by the application.
pub type SpanDescription {
  /// The revision identifies the OpenTelemetry GenAI convention release.
  SpanDescription(
    revision: String,
    name: String,
    attributes: Dict(String, Attribute),
  )
}

/// Describe a run, model or tool without starting a span.
///
/// ### Describe a model call for a tracing adapter <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/span_metadata.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/identity.{type RunId}
/// import dream_agent/money.{type Microdollars}
/// import dream_agent/provider.{type Model}
/// import dream_agent/trace.{
///   type SpanDescription, ModelCall, build_span, set_cost, set_run, set_usage,
/// }
/// import dream_agent/usage.{type Usage}
///
/// pub fn span_metadata(
///   model: Model,
///   run: RunId,
///   usage: Usage,
///   cost: Microdollars,
/// ) -> SpanDescription {
///   build_span(ModelCall(model))
///   |> set_run(run, path: "research")
///   |> set_usage(usage)
///   |> set_cost(cost)
/// }
/// ```
pub fn build_span(operation: Operation) -> SpanDescription {
  case operation {
    AgentRun(name) -> create_span(invoke_agent, agent_name, name)
    ModelCall(model) ->
      create_span(chat, request_model, model.id)
      |> set_attribute(provider_name, Label(model.provider))
    ToolExecution(name) -> create_span(execute_tool, tool_name, name)
    PublishMessage(message) -> create_message_span("publish", message)
    DeliverMessage(message, DeliveryId(delivery)) ->
      create_message_span("process", message)
      |> set_attribute("dream_agent.delivery.id", Label(to_string(delivery)))
  }
}

/// Link metadata to one run. The path is a trace label with no authority.
///
/// ### Describe a model call for a tracing adapter <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/span_metadata.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/identity.{type RunId}
/// import dream_agent/money.{type Microdollars}
/// import dream_agent/provider.{type Model}
/// import dream_agent/trace.{
///   type SpanDescription, ModelCall, build_span, set_cost, set_run, set_usage,
/// }
/// import dream_agent/usage.{type Usage}
///
/// pub fn span_metadata(
///   model: Model,
///   run: RunId,
///   usage: Usage,
///   cost: Microdollars,
/// ) -> SpanDescription {
///   build_span(ModelCall(model))
///   |> set_run(run, path: "research")
///   |> set_usage(usage)
///   |> set_cost(cost)
/// }
/// ```
pub fn set_run(
  span: SpanDescription,
  run: RunId,
  path path: String,
) -> SpanDescription {
  let RunId(id) = run
  span
  |> set_attribute(run_id, Label(to_string(id)))
  |> set_attribute(agent_path, Label(path))
}

/// Record a complete usage observation. Dream Agent's ordinary input and
/// cache token categories are disjoint. OpenTelemetry includes both cache
/// categories in its input total. Replace any previous observation.
///
/// ### Describe a model call for a tracing adapter <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/span_metadata.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/identity.{type RunId}
/// import dream_agent/money.{type Microdollars}
/// import dream_agent/provider.{type Model}
/// import dream_agent/trace.{
///   type SpanDescription, ModelCall, build_span, set_cost, set_run, set_usage,
/// }
/// import dream_agent/usage.{type Usage}
///
/// pub fn span_metadata(
///   model: Model,
///   run: RunId,
///   usage: Usage,
///   cost: Microdollars,
/// ) -> SpanDescription {
///   build_span(ModelCall(model))
///   |> set_run(run, path: "research")
///   |> set_usage(usage)
///   |> set_cost(cost)
/// }
/// ```
pub fn set_usage(span: SpanDescription, usage: Usage) -> SpanDescription {
  let total =
    usage.input_tokens + usage.cache_read_tokens + usage.cache_write_tokens
  span
  |> set_attribute(input_tokens, Measurement(total))
  |> set_attribute(output_tokens, Measurement(usage.output_tokens))
  |> set_cache_measurement(cache_read_tokens, usage.cache_read_tokens)
  |> set_cache_measurement(cache_write_tokens, usage.cache_write_tokens)
}

/// Record a known cost. Omit this step when the price is unknown.
///
/// ### Describe a model call for a tracing adapter <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/span_metadata.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/identity.{type RunId}
/// import dream_agent/money.{type Microdollars}
/// import dream_agent/provider.{type Model}
/// import dream_agent/trace.{
///   type SpanDescription, ModelCall, build_span, set_cost, set_run, set_usage,
/// }
/// import dream_agent/usage.{type Usage}
///
/// pub fn span_metadata(
///   model: Model,
///   run: RunId,
///   usage: Usage,
///   cost: Microdollars,
/// ) -> SpanDescription {
///   build_span(ModelCall(model))
///   |> set_run(run, path: "research")
///   |> set_usage(usage)
///   |> set_cost(cost)
/// }
/// ```
pub fn set_cost(span: SpanDescription, cost: Microdollars) -> SpanDescription {
  set_attribute(span, cost_microdollars, Measurement(microdollars_to_int(cost)))
}

/// Protect a completed span before export. Instrumentation keys and the
/// convention revision are schema constants. Numeric measurements stay exact.
///
/// ### Protect tracing labels before export <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/protected_span.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{type Registry, get_secrets}
/// import dream_agent/trace.{type SpanDescription, remove_span_secrets}
///
/// pub fn protected_span(
///   span: SpanDescription,
///   registry: Registry(services),
/// ) -> SpanDescription {
///   remove_span_secrets(span, get_secrets(registry))
/// }
/// ```
pub fn remove_span_secrets(
  span: SpanDescription,
  secrets: Secrets,
) -> SpanDescription {
  SpanDescription(
    ..span,
    name: remove_secrets(span.name, secrets),
    // The standard dictionary callback takes only the key and value.
    attributes: map_values(span.attributes, fn(_key, value) {
      apply_label(value, secrets)
    }),
  )
}

/// Bind an application adapter, secret patterns and an explicit capture policy.
///
/// ### Trace work in a nested scope <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/trace_work.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/event.{type ReleasedText}
/// import dream_agent/protection.{type Secrets}
/// import dream_agent/trace.{
///   type Capture, type Exporter, type Operation, type Trace, create_trace,
///   run_span,
/// }
/// import gleam/option.{type Option}
///
/// pub fn root_context(
///   adapter: Exporter(handle),
///   secrets: Secrets,
///   capture: Capture,
/// ) -> Trace(handle) {
///   create_trace(adapter, secrets:, capture:)
/// }
///
/// pub fn trace_work(
///   context: Trace(handle),
///   operation: Operation,
///   text: Option(ReleasedText),
///   work: fn(Trace(handle)) -> Result(value, failure),
/// ) -> Result(value, failure) {
///   run_span(context, operation, content: text, work: work)
/// }
/// ```
pub fn create_trace(
  exporter: Exporter(handle),
  secrets secrets: Secrets,
  capture capture: Capture,
) -> Trace(handle) {
  Trace(exporter, None, secrets, capture)
}

/// Scope one operation and propagate its handle only to nested work.
///
/// ### Trace work in a nested scope <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/trace_work.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/event.{type ReleasedText}
/// import dream_agent/protection.{type Secrets}
/// import dream_agent/trace.{
///   type Capture, type Exporter, type Operation, type Trace, create_trace,
///   run_span,
/// }
/// import gleam/option.{type Option}
///
/// pub fn root_context(
///   adapter: Exporter(handle),
///   secrets: Secrets,
///   capture: Capture,
/// ) -> Trace(handle) {
///   create_trace(adapter, secrets:, capture:)
/// }
///
/// pub fn trace_work(
///   context: Trace(handle),
///   operation: Operation,
///   text: Option(ReleasedText),
///   work: fn(Trace(handle)) -> Result(value, failure),
/// ) -> Result(value, failure) {
///   run_span(context, operation, content: text, work: work)
/// }
/// ```
pub fn run_span(
  trace: Trace(handle),
  operation: Operation,
  content content: Option(ReleasedText),
  work work: fn(Trace(handle)) -> Result(value, failure),
) -> Result(value, failure) {
  let span = remove_span_secrets(build_span(operation), trace.secrets)
  let text = get_operation_content(operation, trace, content)
  let handle = trace.exporter.start(trace.parent, span, text)
  let nested = Trace(..trace, parent: Some(handle))
  run_scope(work, nested, trace.exporter.finish, handle)
}

fn create_message_span(name: String, message: MessageId) -> SpanDescription {
  let MessageId(id) = message
  SpanDescription(
    revision,
    name,
    insert(new(), "messaging.message.id", Label(to_string(id))),
  )
}

fn get_operation_content(
  operation: Operation,
  trace: Trace(handle),
  content: Option(ReleasedText),
) -> Option(String) {
  case operation {
    PublishMessage(_) | DeliverMessage(_, _) -> None
    AgentRun(_) | ModelCall(_) | ToolExecution(_) ->
      get_content(trace.capture, content, trace.secrets)
  }
}

fn get_content(
  capture: Capture,
  content: Option(ReleasedText),
  secrets: Secrets,
) -> Option(String) {
  case capture, content {
    CheckedContent, Some(text) -> Some(remove_secrets(get_text(text), secrets))
    _, _ -> None
  }
}

@external(erlang, "dream_agent_trace_ffi", "run_scope")
fn run_scope(
  work: fn(Trace(handle)) -> Result(value, failure),
  nested: Trace(handle),
  finish: fn(handle, Bool) -> Nil,
  handle: handle,
) -> Result(value, failure)

fn create_span(
  operation: String,
  key: String,
  name: String,
) -> SpanDescription {
  let span =
    SpanDescription(
      revision,
      format_name(operation, name),
      insert(new(), operation_name, Label(operation)),
    )
  case name {
    "" -> span
    _ -> set_attribute(span, key, Label(name))
  }
}

fn set_cache_measurement(
  span: SpanDescription,
  key: String,
  count: Int,
) -> SpanDescription {
  case count {
    0 -> SpanDescription(..span, attributes: delete(span.attributes, key))
    _ -> set_attribute(span, key, Measurement(count))
  }
}

fn set_attribute(
  span: SpanDescription,
  key: String,
  value: Attribute,
) -> SpanDescription {
  SpanDescription(..span, attributes: insert(span.attributes, key, value))
}

fn apply_label(value: Attribute, secrets: Secrets) -> Attribute {
  case value {
    Measurement(_) -> value
    Label(text) -> Label(remove_secrets(text, secrets))
  }
}
