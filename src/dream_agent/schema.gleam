//// Define a provider-neutral JSON Schema using typed field builders.
//// Keep the field sequence independent of field values. Field callbacks
//// describe structure and construct records. They must be pure.

import dream_agent/error.{type AgentError, AgentError, ConfigInvalid}
import dream_agent/failure.{
  type ConfigFault, DuplicateChoice, DuplicateField, InvalidFieldContinuation,
}
import dream_errors.{type Error, Invalid}
import gleam/json.{type Json, array, bool, object, string}
import gleam/list.{filter_map, map, try_map}
import gleam/option.{type Option, None}
import gleam/result.{map_error, try}
import gleam/set.{type Set, contains, insert, new}

/// A definition whose type parameter is the value described by its fields.
/// The internal witness lets a field continuation produce the next field.
/// It is never a default for absent input or a value sent to a provider.
pub opaque type Schema(value) {
  /// Keep a construction witness separate from the emitted definition.
  Schema(witness: value, shape: Shape)
}

type Shape {
  TextValue
  IntegerValue
  Choices(labels: List(String))
  Items(element: Shape)
  Fields(properties: List(Property))
  InvalidFields(name: String)
}

type Presence {
  Required
  Optional
}

type Property {
  Property(name: String, description: String, shape: Shape, presence: Presence)
}

/// Describe a JSON string.
///
/// ### Describe a refund request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/refund.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/schema.{
///   type Schema, add_optional_field, build_schema, field, integer_schema,
///   string_schema,
/// }
/// import gleam/option.{type Option}
///
/// pub type RefundInput {
///   RefundInput(order_id: String, amount_cents: Int, note: Option(String))
/// }
///
/// pub fn refund_input() -> Schema(RefundInput) {
///   use order_id <- field("order_id", string_schema(), "The order to refund")
///   use amount_cents <- field("amount_cents", integer_schema(), "Amount in cents")
///   use note <- add_optional_field(
///     "note",
///     string_schema(),
///     "Shown to the approver",
///   )
///   build_schema(RefundInput(order_id:, amount_cents:, note:))
/// }
/// ```
pub fn string_schema() -> Schema(String) {
  Schema("", TextValue)
}

/// Describe a whole number.
///
/// ### Describe a refund request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/refund.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/schema.{
///   type Schema, add_optional_field, build_schema, field, integer_schema,
///   string_schema,
/// }
/// import gleam/option.{type Option}
///
/// pub type RefundInput {
///   RefundInput(order_id: String, amount_cents: Int, note: Option(String))
/// }
///
/// pub fn refund_input() -> Schema(RefundInput) {
///   use order_id <- field("order_id", string_schema(), "The order to refund")
///   use amount_cents <- field("amount_cents", integer_schema(), "Amount in cents")
///   use note <- add_optional_field(
///     "note",
///     string_schema(),
///     "Shown to the approver",
///   )
///   build_schema(RefundInput(order_id:, amount_cents:, note:))
/// }
/// ```
pub fn integer_schema() -> Schema(Int) {
  Schema(0, IntegerValue)
}

/// Pair each wire label with the typed value it represents.
///
/// ### Describe a list of verdicts <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/choices.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/schema.{type Schema, enum_schema, list_schema}
///
/// pub type Verdict {
///   Approve
///   Block
///   Escalate
/// }
///
/// pub fn verdicts() -> Schema(List(Verdict)) {
///   enum_schema(#("approve", Approve), [
///     #("block", Block),
///     #("escalate", Escalate),
///   ])
///   |> list_schema()
/// }
/// ```
pub fn enum_schema(
  first: #(String, value),
  more: List(#(String, value)),
) -> Schema(value) {
  Schema(first.1, Choices([first.0, ..map(more, get_label)]))
}

/// Describe an array using the supplied element definition.
///
/// ### Describe a list of verdicts <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/choices.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/schema.{type Schema, enum_schema, list_schema}
///
/// pub type Verdict {
///   Approve
///   Block
///   Escalate
/// }
///
/// pub fn verdicts() -> Schema(List(Verdict)) {
///   enum_schema(#("approve", Approve), [
///     #("block", Block),
///     #("escalate", Escalate),
///   ])
///   |> list_schema()
/// }
/// ```
pub fn list_schema(element: Schema(value)) -> Schema(List(value)) {
  Schema([], Items(element.shape))
}

/// Add a required field. Use its value only to construct the final record.
///
/// ### Describe a refund request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/refund.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/schema.{
///   type Schema, add_optional_field, build_schema, field, integer_schema,
///   string_schema,
/// }
/// import gleam/option.{type Option}
///
/// pub type RefundInput {
///   RefundInput(order_id: String, amount_cents: Int, note: Option(String))
/// }
///
/// pub fn refund_input() -> Schema(RefundInput) {
///   use order_id <- field("order_id", string_schema(), "The order to refund")
///   use amount_cents <- field("amount_cents", integer_schema(), "Amount in cents")
///   use note <- add_optional_field(
///     "note",
///     string_schema(),
///     "Shown to the approver",
///   )
///   build_schema(RefundInput(order_id:, amount_cents:, note:))
/// }
/// ```
pub fn field(
  name: String,
  schema: Schema(value),
  description: String,
  next: fn(value) -> Schema(record),
) -> Schema(record) {
  let property = Property(name, description, schema.shape, Required)
  add_field(next(schema.witness), property)
}

/// Declare an optional property. Missing and null are distinct in JSON.
///
/// ### Describe a refund request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/refund.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/schema.{
///   type Schema, add_optional_field, build_schema, field, integer_schema,
///   string_schema,
/// }
/// import gleam/option.{type Option}
///
/// pub type RefundInput {
///   RefundInput(order_id: String, amount_cents: Int, note: Option(String))
/// }
///
/// pub fn refund_input() -> Schema(RefundInput) {
///   use order_id <- field("order_id", string_schema(), "The order to refund")
///   use amount_cents <- field("amount_cents", integer_schema(), "Amount in cents")
///   use note <- add_optional_field(
///     "note",
///     string_schema(),
///     "Shown to the approver",
///   )
///   build_schema(RefundInput(order_id:, amount_cents:, note:))
/// }
/// ```
pub fn add_optional_field(
  name: String,
  schema: Schema(value),
  description: String,
  next: fn(Option(value)) -> Schema(record),
) -> Schema(record) {
  let property = Property(name, description, schema.shape, Optional)
  add_field(next(None), property)
}

/// Finish an object, closing it to properties outside the declaration.
///
/// ### Describe a refund request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/refund.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/schema.{
///   type Schema, add_optional_field, build_schema, field, integer_schema,
///   string_schema,
/// }
/// import gleam/option.{type Option}
///
/// pub type RefundInput {
///   RefundInput(order_id: String, amount_cents: Int, note: Option(String))
/// }
///
/// pub fn refund_input() -> Schema(RefundInput) {
///   use order_id <- field("order_id", string_schema(), "The order to refund")
///   use amount_cents <- field("amount_cents", integer_schema(), "Amount in cents")
///   use note <- add_optional_field(
///     "note",
///     string_schema(),
///     "Shown to the approver",
///   )
///   build_schema(RefundInput(order_id:, amount_cents:, note:))
/// }
/// ```
pub fn build_schema(record: record) -> Schema(record) {
  Schema(record, Fields([]))
}

/// Encode a schema for an adapter. Ambiguous names and invalid field
/// continuations return a typed configuration fault before dispatch.
///
/// ### Export a schema to JSON <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/document.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/schema.{integer_schema, schema_to_json}
/// import dream_errors.{type Error}
/// import gleam/json.{type Json}
///
/// pub fn document() -> Result(Json, Error(AgentError)) {
///   schema_to_json(integer_schema())
/// }
/// ```
pub fn schema_to_json(
  schema: Schema(value),
) -> Result(Json, Error(AgentError)) {
  shape_to_json(schema.shape)
  |> map_error(config_fault_to_error)
}

fn config_fault_to_error(reason: ConfigFault) -> Error(AgentError) {
  Invalid(
    "Invalid schema definition",
    AgentError(run_id: None, agent: None, reason: ConfigInvalid(reason)),
  )
}

fn get_label(choice: #(String, value)) -> String {
  choice.0
}

fn add_field(schema: Schema(record), property: Property) -> Schema(record) {
  case schema.shape {
    Fields(properties) ->
      Schema(..schema, shape: Fields([property, ..properties]))
    InvalidFields(_) -> schema
    _ -> Schema(..schema, shape: InvalidFields(property.name))
  }
}

fn shape_to_json(shape: Shape) -> Result(Json, ConfigFault) {
  use entries <- try(shape_to_entries(shape))
  Ok(object(entries))
}

fn shape_to_entries(
  shape: Shape,
) -> Result(List(#(String, Json)), ConfigFault) {
  case shape {
    TextValue -> Ok([#("type", string("string"))])
    IntegerValue -> Ok([#("type", string("integer"))])
    Choices(labels) -> choices_to_entries(labels)
    Items(element) -> items_to_entries(element)
    Fields(properties) -> fields_to_entries(properties)
    InvalidFields(name) -> Error(InvalidFieldContinuation(name))
  }
}

fn choices_to_entries(
  labels: List(String),
) -> Result(List(#(String, Json)), ConfigFault) {
  use Nil <- try(validate_names(labels, new(), DuplicateChoice))
  Ok([#("type", string("string")), #("enum", array(labels, string))])
}

fn items_to_entries(
  element: Shape,
) -> Result(List(#(String, Json)), ConfigFault) {
  use items <- try(shape_to_json(element))
  Ok([#("type", string("array")), #("items", items)])
}

fn fields_to_entries(
  properties: List(Property),
) -> Result(List(#(String, Json)), ConfigFault) {
  use Nil <- try(validate_names(
    map(properties, get_name),
    new(),
    DuplicateField,
  ))
  use entries <- try(try_map(properties, property_to_entry))
  let required = filter_map(properties, get_required_name)
  Ok([
    #("type", string("object")),
    #("properties", object(entries)),
    #("required", array(required, string)),
    #("additionalProperties", bool(False)),
  ])
}

fn property_to_entry(
  property: Property,
) -> Result(#(String, Json), ConfigFault) {
  use entries <- try(shape_to_entries(property.shape))
  let description = #("description", string(property.description))
  Ok(#(property.name, object([description, ..entries])))
}

fn get_name(property: Property) -> String {
  property.name
}

fn get_required_name(property: Property) -> Result(String, Nil) {
  case property.presence {
    Required -> Ok(property.name)
    Optional -> Error(Nil)
  }
}

fn validate_names(
  names: List(String),
  seen: Set(String),
  duplicate: fn(String) -> ConfigFault,
) -> Result(Nil, ConfigFault) {
  case names {
    [] -> Ok(Nil)
    [name, ..rest] -> validate_name(name, rest, seen, duplicate)
  }
}

fn validate_name(
  name: String,
  rest: List(String),
  seen: Set(String),
  duplicate: fn(String) -> ConfigFault,
) -> Result(Nil, ConfigFault) {
  case contains(seen, name) {
    True -> Error(duplicate(name))
    False -> validate_names(rest, insert(seen, name), duplicate)
  }
}
