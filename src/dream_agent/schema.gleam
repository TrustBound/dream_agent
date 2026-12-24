//// Define a provider-neutral JSON Schema using typed field builders.
//// Keep the field sequence independent of field values. Field callbacks
//// describe structure and construct records. They must be pure.

import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  type ConfigFault, type PathPart, ChangedDefinition, DuplicateChoice,
  DuplicateField, ExpectedFormObject, Field, Index, InvalidFieldContinuation,
  MalformedJson, MissingField, PasswordField, SchemaFault, UnexpectedField,
  UnknownChoice, WrongType,
}
import dream_agent/outcome.{AnswerInvalid, ConfigInvalid}
import dream_errors.{type Error}
import gleam/dict.{type Dict, from_list, get, keys}
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode.{
  type Decoder, bool as boolean, dict, dynamic, int, list, run, string as text,
}
import gleam/json.{type Json, array, bool, object, parse, string}
import gleam/list.{filter_map, map, reverse, sort, try_each, try_map}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error, try}
import gleam/set.{type Set, contains, insert, new}
import gleam/string.{compare, lowercase, trim}

/// A definition whose type parameter is the value described by its fields.
/// The internal witness lets a field continuation produce the next field.
/// It is never a default for absent input or a value sent to a provider.
pub opaque type Schema(value) {
  /// Keep a construction witness separate from the emitted definition.
  Schema(witness: value, shape: Shape, reader: Reader(value))
}

/// Detailed location and cause of an invalid input.
pub type SchemaFault =
  failure.SchemaFault

type Properties =
  Dict(String, Dynamic)

type Reader(value) {
  Value(fn(Dynamic) -> Result(value, SchemaFault))
  Enum(List(#(String, value)), Dict(String, value))
  Record(fn(Properties) -> Result(value, SchemaFault), Set(String))
}

type Shape {
  TextValue
  BooleanValue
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
  Schema("", TextValue, Value(parse_value(_, text)))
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
  Schema(0, IntegerValue, Value(parse_value(_, int)))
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
  let choices = [first, ..more]
  let values = from_list(choices)
  Schema(first.1, Choices(map(choices, get_label)), Enum(choices, values))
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
  Schema([], Items(element.shape), Value(parse_array(_, element)))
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
  let tail = next(schema.witness)
  add_field(tail, property, parse_required(_, name, schema, next, tail.shape))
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
  let tail = next(None)
  add_field(tail, property, parse_optional(_, name, schema, next, tail.shape))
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
  Schema(record, Fields([]), Record(fn(_) { Ok(record) }, new()))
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

/// Parse JSON using the same closed definition sent to the provider.
/// Missing optional keys become None. Present values must match their types.
/// Inspect AnswerInvalid for a path and cause. Keep diagnostics private.
///
/// ### Read a typed answer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/answers.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/schema.{build_schema, field, integer_schema, parse_input}
/// import dream_errors.{type Error}
///
/// pub fn answers() -> Result(Int, Error(AgentError)) {
///   let schema = {
///     use amount <- field("amount_cents", integer_schema(), "Amount in cents")
///     build_schema(amount)
///   }
///   parse_input("{\"amount_cents\":250}", using: schema)
/// }
/// ```
pub fn parse_input(
  input: String,
  using schema: Schema(value),
) -> Result(value, Error(AgentError)) {
  use _definition <- try(schema_to_json(schema))
  use data <- try(
    parse(input, dynamic)
    |> map_error(MalformedJson)
    |> map_error(SchemaFault([], _))
    |> map_error(schema_fault_to_error),
  )
  parse_data(data, schema) |> map_error(schema_fault_to_error)
}

/// Describe a JSON boolean without accepting a string in its place.
///
/// ### Read a boolean field <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/multiple_selection.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/schema.{boolean_schema, parse_input}
/// import dream_errors.{type Error}
///
/// pub fn multiple_selection(raw: String) -> Result(Bool, Error(AgentError)) {
///   parse_input(raw, using: boolean_schema())
/// }
/// ```
pub fn boolean_schema() -> Schema(Bool) {
  Schema(False, BooleanValue, Value(parse_value(_, boolean)))
}

/// Render the object schema for a question, checking all nested fields.
/// The schema language contains no password type. The harness must also
/// review labels and descriptions before presenting untrusted content.
///
/// ### Check the schema before rendering <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/form_definition.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/schema.{type Schema, form_to_json}
/// import dream_errors.{type Error}
/// import gleam/json.{type Json}
///
/// pub fn form_definition(
///   schema: Schema(value),
/// ) -> Result(Json, Error(AgentError)) {
///   form_to_json(schema)
/// }
/// ```
pub fn form_to_json(schema: Schema(value)) -> Result(Json, Error(AgentError)) {
  use definition <- try(schema_to_json(schema))
  use Nil <- try(
    validate_form(schema.shape) |> map_error(config_fault_to_error),
  )
  Ok(definition)
}

/// Keep the typed choices in declaration order for route registration.
@internal
pub fn get_choices(schema: Schema(value)) -> List(#(String, value)) {
  case schema.reader {
    Enum(choices, _) -> choices
    _ -> []
  }
}

fn schema_fault_to_error(fault: SchemaFault) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, AnswerInvalid(fault)))
}

fn parse_value(
  data: Dynamic,
  decoder: Decoder(value),
) -> Result(value, SchemaFault) {
  run(data, decoder) |> map_error(WrongType) |> map_error(SchemaFault([], _))
}

fn parse_data(
  data: Dynamic,
  schema: Schema(value),
) -> Result(value, SchemaFault) {
  case schema.reader {
    Value(read) -> read(data)
    Enum(_, choices) -> parse_choice(data, choices)
    Record(read, names) -> parse_object(data, names, read)
  }
}

fn parse_choice(
  data: Dynamic,
  choices: Dict(String, value),
) -> Result(value, SchemaFault) {
  use label <- try(parse_value(data, text))
  case get(choices, label) {
    Ok(value) -> Ok(value)
    Error(Nil) -> Error(SchemaFault([], UnknownChoice))
  }
}

fn parse_array(
  data: Dynamic,
  element: Schema(value),
) -> Result(List(value), SchemaFault) {
  use items <- try(parse_value(data, list(dynamic)))
  parse_items(items, element, 0, [])
}

fn parse_items(
  items: List(Dynamic),
  element: Schema(value),
  index: Int,
  values: List(value),
) -> Result(List(value), SchemaFault) {
  case items {
    [] -> Ok(reverse(values))
    [item, ..rest] -> {
      use value <- try(
        parse_data(item, element) |> map_error(add_location(_, Index(index))),
      )
      parse_items(rest, element, index + 1, [value, ..values])
    }
  }
}

fn add_location(fault: SchemaFault, part: PathPart) -> SchemaFault {
  SchemaFault(..fault, path: [part, ..fault.path])
}

fn parse_object(
  data: Dynamic,
  allowed: Set(String),
  read: fn(Properties) -> Result(value, SchemaFault),
) -> Result(value, SchemaFault) {
  use fields <- try(parse_value(data, dict(text, dynamic)))
  use Nil <- try(validate_fields(sort(keys(fields), compare), allowed))
  read(fields)
}

fn validate_fields(
  names: List(String),
  allowed: Set(String),
) -> Result(Nil, SchemaFault) {
  case names {
    [] -> Ok(Nil)
    [name, ..rest] -> validate_field(name, rest, allowed)
  }
}

fn validate_field(
  name: String,
  rest: List(String),
  allowed: Set(String),
) -> Result(Nil, SchemaFault) {
  case contains(allowed, name) {
    True -> validate_fields(rest, allowed)
    False -> Error(SchemaFault([Field(name)], UnexpectedField))
  }
}

fn parse_required(
  fields: Properties,
  name: String,
  schema: Schema(value),
  next: fn(value) -> Schema(record),
  expected: Shape,
) -> Result(record, SchemaFault) {
  case get(fields, name) {
    Error(Nil) -> Error(SchemaFault([Field(name)], MissingField))
    Ok(input) -> {
      use value <- try(
        parse_data(input, schema) |> map_error(add_location(_, Field(name))),
      )
      parse_record(fields, next(value), expected)
    }
  }
}

fn parse_optional(
  fields: Properties,
  name: String,
  schema: Schema(value),
  next: fn(Option(value)) -> Schema(record),
  expected: Shape,
) -> Result(record, SchemaFault) {
  case get(fields, name) {
    Error(Nil) -> parse_record(fields, next(None), expected)
    Ok(input) -> {
      use value <- try(
        parse_data(input, schema) |> map_error(add_location(_, Field(name))),
      )
      parse_record(fields, next(Some(value)), expected)
    }
  }
}

fn parse_record(
  fields: Properties,
  tail: Schema(record),
  expected: Shape,
) -> Result(record, SchemaFault) {
  case tail.reader {
    Record(read, _) if tail.shape == expected -> read(fields)
    _ -> Error(SchemaFault([], ChangedDefinition))
  }
}

fn config_fault_to_error(reason: ConfigFault) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, ConfigInvalid(reason)))
}

fn get_label(choice: #(String, value)) -> String {
  choice.0
}

fn add_field(
  schema: Schema(record),
  property: Property,
  read: fn(Properties) -> Result(record, SchemaFault),
) -> Schema(record) {
  case schema.shape {
    Fields(properties) ->
      Schema(
        ..schema,
        shape: Fields([property, ..properties]),
        reader: Record(
          read,
          set.from_list(map([property, ..properties], get_name)),
        ),
      )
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
    BooleanValue -> Ok([#("type", string("boolean"))])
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

fn validate_form(shape: Shape) -> Result(Nil, ConfigFault) {
  case shape {
    Fields(properties) -> try_each(properties, validate_property)
    _ -> Error(ExpectedFormObject)
  }
}

fn validate_property(property: Property) -> Result(Nil, ConfigFault) {
  case lowercase(trim(property.name)) {
    "password" -> Error(PasswordField(property.name))
    _ -> validate_nested_fields(property.shape)
  }
}

fn validate_nested_fields(shape: Shape) -> Result(Nil, ConfigFault) {
  case shape {
    Fields(_) -> validate_form(shape)
    Items(element) -> validate_nested_fields(element)
    _ -> Ok(Nil)
  }
}
