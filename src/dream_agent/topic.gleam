//// Assemble typed messages without a dispatcher, persistence or a model.
//// A trusted store resolves the original topic version and authorizes access.

import dream_access.{type AgentRef}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type DefinitionVersion}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/outcome.{DefinitionUnavailable}
import dream_agent/schema.{type Schema, parse_input, string_schema}
import dream_errors.{type Error}
import dream_uuid.{type Uuid, to_string}
import gleam/json.{type Json, string}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

/// A stable publication identity shared by every delivery.
pub type MessageId {
  /// The harness supplies the original row identity.
  MessageId(Uuid)
}

/// A scoped publication contract with optional routing functions.
pub opaque type Topic(value) {
  /// Only the source determines the wire representation.
  Topic(
    source: Source(value),
    key: Option(fn(value) -> String),
    subject: Option(fn(value) -> String),
  )
}

/// Resolve a named codec or the producing agent's pinned output.
pub type Source(value) {
  /// Keep the name and version with the message in the trusted store.
  Named(codec: PayloadCodec(value))
  /// Match the producer by reference and read output under its run pin.
  Completion(producer: AgentRef)
}

/// Paired JSON reader and writer for a named topic.
pub type PayloadCodec(value) {
  /// Check their agreement with representative values before registration.
  PayloadCodec(
    name: String,
    version: DefinitionVersion,
    schema: Schema(value),
    write: fn(value) -> Json,
  )
}

/// Message metadata stays fixed across encoding, delivery and recovery.
pub type Message(value) {
  /// The body can be stored separately from the original routing evidence.
  Message(id: MessageId, key: String, subject: Option(String), body: value)
}

/// Wire data for a named topic. Keep the body separate on durable storage.
pub type Publication {
  /// Resolve the original version in the authorized scope before delivery.
  Publication(
    name: String,
    version: DefinitionVersion,
    id: MessageId,
    key: String,
    subject: Option(String),
    body: String,
  )
}

/// Define a named message with a versioned schema and JSON writer.
///
/// ### Route a structured event by its fields <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/alert_topic.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/identity.{DefinitionVersion}
/// import dream_agent/schema.{build_schema, field, string_schema}
/// import dream_agent/topic.{
///   type Topic, set_message_key, set_message_subject, topic,
/// }
/// import gleam/json.{type Json, object, string}
///
/// pub type Alert {
///   Alert(id: String, service: String)
/// }
///
/// pub fn alert_topic() -> Topic(Alert) {
///   let schema = {
///     use id <- field("id", string_schema(), "Event identifier")
///     use service <- field("service", string_schema(), "Affected service")
///     build_schema(Alert(id, service))
///   }
///   topic(
///     name: "alert.fired",
///     version: DefinitionVersion("v1"),
///     schema:,
///     to_json: alert_to_json,
///   )
///   |> set_message_key(get_alert_id)
///   |> set_message_subject(get_alert_subject)
/// }
///
/// fn alert_to_json(alert: Alert) -> Json {
///   object([#("id", string(alert.id)), #("service", string(alert.service))])
/// }
///
/// fn get_alert_id(alert: Alert) -> String {
///   alert.id
/// }
///
/// fn get_alert_subject(alert: Alert) -> String {
///   "service/" <> alert.service
/// }
/// ```
pub fn topic(
  name name: String,
  version version: DefinitionVersion,
  schema schema: Schema(value),
  to_json writer: fn(value) -> Json,
) -> Topic(value) {
  Topic(Named(PayloadCodec(name, version, schema, writer)), None, None)
}

/// Use a JSON string for both publication and delivery.
///
/// ### Declare a versioned text channel <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/text_channel.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/identity.{type DefinitionVersion}
/// import dream_agent/topic.{type Topic, create_text_topic}
///
/// pub fn text_channel(version: DefinitionVersion) -> Topic(String) {
///   create_text_topic(name: "notes", version:)
/// }
/// ```
pub fn create_text_topic(
  name name: String,
  version version: DefinitionVersion,
) -> Topic(String) {
  topic(name:, version:, schema: string_schema(), to_json: string)
}

/// Derive the deduplication key from the original typed message.
///
/// ### Route a structured event by its fields <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/alert_topic.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/identity.{DefinitionVersion}
/// import dream_agent/schema.{build_schema, field, string_schema}
/// import dream_agent/topic.{
///   type Topic, set_message_key, set_message_subject, topic,
/// }
/// import gleam/json.{type Json, object, string}
///
/// pub type Alert {
///   Alert(id: String, service: String)
/// }
///
/// pub fn alert_topic() -> Topic(Alert) {
///   let schema = {
///     use id <- field("id", string_schema(), "Event identifier")
///     use service <- field("service", string_schema(), "Affected service")
///     build_schema(Alert(id, service))
///   }
///   topic(
///     name: "alert.fired",
///     version: DefinitionVersion("v1"),
///     schema:,
///     to_json: alert_to_json,
///   )
///   |> set_message_key(get_alert_id)
///   |> set_message_subject(get_alert_subject)
/// }
///
/// fn alert_to_json(alert: Alert) -> Json {
///   object([#("id", string(alert.id)), #("service", string(alert.service))])
/// }
///
/// fn get_alert_id(alert: Alert) -> String {
///   alert.id
/// }
///
/// fn get_alert_subject(alert: Alert) -> String {
///   "service/" <> alert.service
/// }
/// ```
pub fn set_message_key(
  topic: Topic(value),
  key: fn(value) -> String,
) -> Topic(value) {
  Topic(..topic, key: Some(key))
}

/// Identify a session subject independently from the deduplication key.
///
/// ### Route a structured event by its fields <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/alert_topic.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/identity.{DefinitionVersion}
/// import dream_agent/schema.{build_schema, field, string_schema}
/// import dream_agent/topic.{
///   type Topic, set_message_key, set_message_subject, topic,
/// }
/// import gleam/json.{type Json, object, string}
///
/// pub type Alert {
///   Alert(id: String, service: String)
/// }
///
/// pub fn alert_topic() -> Topic(Alert) {
///   let schema = {
///     use id <- field("id", string_schema(), "Event identifier")
///     use service <- field("service", string_schema(), "Affected service")
///     build_schema(Alert(id, service))
///   }
///   topic(
///     name: "alert.fired",
///     version: DefinitionVersion("v1"),
///     schema:,
///     to_json: alert_to_json,
///   )
///   |> set_message_key(get_alert_id)
///   |> set_message_subject(get_alert_subject)
/// }
///
/// fn alert_to_json(alert: Alert) -> Json {
///   object([#("id", string(alert.id)), #("service", string(alert.service))])
/// }
///
/// fn get_alert_id(alert: Alert) -> String {
///   alert.id
/// }
///
/// fn get_alert_subject(alert: Alert) -> String {
///   "service/" <> alert.service
/// }
/// ```
pub fn set_message_subject(
  topic: Topic(value),
  subject: fn(value) -> String,
) -> Topic(value) {
  Topic(..topic, subject: Some(subject))
}

/// Select a named codec or a producer for this subscription.
///
/// ### Check a named message round trip <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/deliver_alert.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/topic.{
///   type Message, type MessageId, type Topic, Completion, Named, build_message,
///   deserialize_publication, get_source, serialize_publication,
/// }
/// import dream_errors.{type Error}
/// import gleam/option.{type Option, None, Some}
///
/// pub fn deliver_alert(
///   channel: Topic(value),
///   body: value,
///   id: MessageId,
/// ) -> Option(Result(Message(value), Error(AgentError))) {
///   case get_source(channel) {
///     Named(codec) -> {
///       let message = build_message(channel, body, id:)
///       let stored = serialize_publication(message, using: codec)
///       Some(deserialize_publication(stored, using: codec))
///     }
///     Completion(_) -> None
///   }
/// }
/// ```
pub fn get_source(topic: Topic(value)) -> Source(value) {
  topic.source
}

/// Build routing evidence once. Without a custom key, use the message ID.
///
/// ### Check a named message round trip <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/deliver_alert.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/topic.{
///   type Message, type MessageId, type Topic, Completion, Named, build_message,
///   deserialize_publication, get_source, serialize_publication,
/// }
/// import dream_errors.{type Error}
/// import gleam/option.{type Option, None, Some}
///
/// pub fn deliver_alert(
///   channel: Topic(value),
///   body: value,
///   id: MessageId,
/// ) -> Option(Result(Message(value), Error(AgentError))) {
///   case get_source(channel) {
///     Named(codec) -> {
///       let message = build_message(channel, body, id:)
///       let stored = serialize_publication(message, using: codec)
///       Some(deserialize_publication(stored, using: codec))
///     }
///     Completion(_) -> None
///   }
/// }
/// ```
pub fn build_message(
  topic: Topic(value),
  body: value,
  id id: MessageId,
) -> Message(value) {
  let key = case topic.key {
    Some(get_key) -> get_key(body)
    None -> {
      let MessageId(uuid) = id
      to_string(uuid)
    }
  }
  Message(id, key, get_subject(topic, body), body)
}

/// Encode only the body. Persist the selected name and version alongside it.
///
/// ### Check a named message round trip <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/deliver_alert.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/topic.{
///   type Message, type MessageId, type Topic, Completion, Named, build_message,
///   deserialize_publication, get_source, serialize_publication,
/// }
/// import dream_errors.{type Error}
/// import gleam/option.{type Option, None, Some}
///
/// pub fn deliver_alert(
///   channel: Topic(value),
///   body: value,
///   id: MessageId,
/// ) -> Option(Result(Message(value), Error(AgentError))) {
///   case get_source(channel) {
///     Named(codec) -> {
///       let message = build_message(channel, body, id:)
///       let stored = serialize_publication(message, using: codec)
///       Some(deserialize_publication(stored, using: codec))
///     }
///     Completion(_) -> None
///   }
/// }
/// ```
pub fn serialize_publication(
  message: Message(value),
  using codec: PayloadCodec(value),
) -> Publication {
  let body = json.to_string(codec.write(message.body))
  Publication(
    codec.name,
    codec.version,
    message.id,
    message.key,
    message.subject,
    body,
  )
}

/// Read a named publication under its original codec. Keep routing evidence.
///
/// ### Check a named message round trip <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/deliver_alert.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/topic.{
///   type Message, type MessageId, type Topic, Completion, Named, build_message,
///   deserialize_publication, get_source, serialize_publication,
/// }
/// import dream_errors.{type Error}
/// import gleam/option.{type Option, None, Some}
///
/// pub fn deliver_alert(
///   channel: Topic(value),
///   body: value,
///   id: MessageId,
/// ) -> Option(Result(Message(value), Error(AgentError))) {
///   case get_source(channel) {
///     Named(codec) -> {
///       let message = build_message(channel, body, id:)
///       let stored = serialize_publication(message, using: codec)
///       Some(deserialize_publication(stored, using: codec))
///     }
///     Completion(_) -> None
///   }
/// }
/// ```
pub fn deserialize_publication(
  message: Publication,
  using codec: PayloadCodec(value),
) -> Result(Message(value), Error(AgentError)) {
  use Nil <- try(require_codec(message, codec))
  use body <- try(parse_input(message.body, using: codec.schema))
  Ok(Message(message.id, message.key, message.subject, body))
}

// Only a managed binding can link the producer and its output type.
@internal
pub fn create_completion(producer: AgentRef) -> Topic(output) {
  Topic(Completion(producer), None, None)
}

fn get_subject(topic: Topic(value), body: value) -> Option(String) {
  case topic.subject {
    Some(subject) -> Some(subject(body))
    None -> None
  }
}

fn require_codec(
  message: Publication,
  codec: PayloadCodec(value),
) -> Result(Nil, Error(AgentError)) {
  case message.name == codec.name, message.version == codec.version {
    True, True -> Ok(Nil)
    _, _ -> Error(create_error(DefinitionUnavailable))
  }
}
