//// Define a typed collection and select the audience for each item.
//// The store owns authentication, current authorization and source checks.
//// A memory save never promotes a procedure to trusted instructions.

import dream_access.{type AudienceAccess}
import dream_agent/error.{type AgentError}
import dream_agent/history.{
  type Origin, type Source, type Sourced, Derived, Original, Untraceable,
  create_denial, require_organization,
}
import dream_agent/schema.{type Schema, parse_input}
import dream_agent/tool.{type Tool}
import dream_errors.{type Error}
import gleam/json.{type Json, to_string}
import gleam/list.{all, try_each}
import gleam/result.{try}

/// Apply the item predicate to every authorized reader inside the store query.
pub type Audience {
  /// Every authorized reader in this organization.
  Everyone
  /// Only the owner resolved by the trusted writer.
  Owner
  /// Each reader must qualify under a listed role.
  Roles(List(String))
}

/// Portable search text. The caller supplies authorization separately.
pub type Search {
  /// The store selects a retrieval strategy for the collection.
  Search(text: String)
}

/// Bind these operations to the authorized collection and its dependencies.
pub type Store(services, item) {
  /// Return only sourced matches visible to all readers.
  Store(
    find: fn(Search, AudienceAccess) ->
      Result(List(Sourced(item)), Error(AgentError)),
    save: fn(item, Audience, Origin) -> Result(Nil, Error(AgentError)),
    forget: fn(Search, AudienceAccess) -> Result(Int, Error(AgentError)),
    tools: fn() -> List(Tool(services)),
  )
}

/// The item contract before selecting a store.
pub opaque type Definition(item) {
  /// A readable description is separate from the persisted representation.
  Definition(
    name: String,
    schema: Schema(item),
    writer: fn(item) -> Json,
    describe: fn(item) -> String,
  )
}

/// A typed store still requires an audience selector.
pub opaque type Collection(services, item) {
  /// Both sides use exactly the same item type.
  Collection(definition: Definition(item), store: Store(services, item))
}

/// A complete definition. No audience is inferred from its name.
pub opaque type Memory(services, item) {
  /// Evaluate visibility for the actual item when saving.
  Memory(collection: Collection(services, item), select: fn(item) -> Audience)
}

/// Bind the schema, writer and description to one type.
///
/// ### Declare an owner-scoped memory <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/typed_memory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Origin}
/// import dream_agent/memory.{
///   type Memory, type Store, item_to_text, memory, owner_audience, parse_item,
///   save_item, serialize_item, set_audience, set_store,
/// }
/// import dream_agent/schema.{string_schema}
/// import dream_errors.{type Error}
/// import gleam/function.{identity}
/// import gleam/json.{string}
///
/// pub fn notes(store: Store(services, String)) -> Memory(services, String) {
///   memory(
///     name: "notes",
///     schema: string_schema(),
///     to_json: string,
///     describe: identity,
///   )
///   |> set_store(store)
///   |> set_audience(owner_audience)
/// }
///
/// pub fn round_trip(
///   definition: Memory(services, String),
///   note: String,
/// ) -> Result(String, Error(AgentError)) {
///   let encoded = serialize_item(definition, note)
///   parse_item(definition, encoded)
/// }
///
/// pub fn record(
///   definition: Memory(services, String),
///   note: String,
///   source: Origin,
/// ) -> Result(Nil, Error(AgentError)) {
///   save_item(definition, note, origin: source)
/// }
///
/// pub fn preview(definition: Memory(services, String), note: String) -> String {
///   item_to_text(definition, note)
/// }
/// ```
pub fn memory(
  name name: String,
  schema schema: Schema(item),
  to_json writer: fn(item) -> Json,
  describe describe: fn(item) -> String,
) -> Definition(item) {
  Definition(name, schema, writer, describe)
}

/// Select the store before assigning visibility.
///
/// ### Declare an owner-scoped memory <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/typed_memory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Origin}
/// import dream_agent/memory.{
///   type Memory, type Store, item_to_text, memory, owner_audience, parse_item,
///   save_item, serialize_item, set_audience, set_store,
/// }
/// import dream_agent/schema.{string_schema}
/// import dream_errors.{type Error}
/// import gleam/function.{identity}
/// import gleam/json.{string}
///
/// pub fn notes(store: Store(services, String)) -> Memory(services, String) {
///   memory(
///     name: "notes",
///     schema: string_schema(),
///     to_json: string,
///     describe: identity,
///   )
///   |> set_store(store)
///   |> set_audience(owner_audience)
/// }
///
/// pub fn round_trip(
///   definition: Memory(services, String),
///   note: String,
/// ) -> Result(String, Error(AgentError)) {
///   let encoded = serialize_item(definition, note)
///   parse_item(definition, encoded)
/// }
///
/// pub fn record(
///   definition: Memory(services, String),
///   note: String,
///   source: Origin,
/// ) -> Result(Nil, Error(AgentError)) {
///   save_item(definition, note, origin: source)
/// }
///
/// pub fn preview(definition: Memory(services, String), note: String) -> String {
///   item_to_text(definition, note)
/// }
/// ```
pub fn set_store(
  definition: Definition(item),
  store: Store(services, item),
) -> Collection(services, item) {
  Collection(definition, store)
}

/// Finish the definition with an explicit item audience.
///
/// ### Declare an owner-scoped memory <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/typed_memory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Origin}
/// import dream_agent/memory.{
///   type Memory, type Store, item_to_text, memory, owner_audience, parse_item,
///   save_item, serialize_item, set_audience, set_store,
/// }
/// import dream_agent/schema.{string_schema}
/// import dream_errors.{type Error}
/// import gleam/function.{identity}
/// import gleam/json.{string}
///
/// pub fn notes(store: Store(services, String)) -> Memory(services, String) {
///   memory(
///     name: "notes",
///     schema: string_schema(),
///     to_json: string,
///     describe: identity,
///   )
///   |> set_store(store)
///   |> set_audience(owner_audience)
/// }
///
/// pub fn round_trip(
///   definition: Memory(services, String),
///   note: String,
/// ) -> Result(String, Error(AgentError)) {
///   let encoded = serialize_item(definition, note)
///   parse_item(definition, encoded)
/// }
///
/// pub fn record(
///   definition: Memory(services, String),
///   note: String,
///   source: Origin,
/// ) -> Result(Nil, Error(AgentError)) {
///   save_item(definition, note, origin: source)
/// }
///
/// pub fn preview(definition: Memory(services, String), note: String) -> String {
///   item_to_text(definition, note)
/// }
/// ```
pub fn set_audience(
  collection: Collection(services, item),
  select: fn(item) -> Audience,
) -> Memory(services, item) {
  Memory(collection, select)
}

/// Select owner-only visibility for every item.
///
/// ### Declare an owner-scoped memory <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/typed_memory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Origin}
/// import dream_agent/memory.{
///   type Memory, type Store, item_to_text, memory, owner_audience, parse_item,
///   save_item, serialize_item, set_audience, set_store,
/// }
/// import dream_agent/schema.{string_schema}
/// import dream_errors.{type Error}
/// import gleam/function.{identity}
/// import gleam/json.{string}
///
/// pub fn notes(store: Store(services, String)) -> Memory(services, String) {
///   memory(
///     name: "notes",
///     schema: string_schema(),
///     to_json: string,
///     describe: identity,
///   )
///   |> set_store(store)
///   |> set_audience(owner_audience)
/// }
///
/// pub fn round_trip(
///   definition: Memory(services, String),
///   note: String,
/// ) -> Result(String, Error(AgentError)) {
///   let encoded = serialize_item(definition, note)
///   parse_item(definition, encoded)
/// }
///
/// pub fn record(
///   definition: Memory(services, String),
///   note: String,
///   source: Origin,
/// ) -> Result(Nil, Error(AgentError)) {
///   save_item(definition, note, origin: source)
/// }
///
/// pub fn preview(definition: Memory(services, String), note: String) -> String {
///   item_to_text(definition, note)
/// }
/// ```
pub fn owner_audience(_item: item) -> Audience {
  Owner
}

/// Preserve the exact JSON representation independently of display text.
///
/// ### Declare an owner-scoped memory <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/typed_memory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Origin}
/// import dream_agent/memory.{
///   type Memory, type Store, item_to_text, memory, owner_audience, parse_item,
///   save_item, serialize_item, set_audience, set_store,
/// }
/// import dream_agent/schema.{string_schema}
/// import dream_errors.{type Error}
/// import gleam/function.{identity}
/// import gleam/json.{string}
///
/// pub fn notes(store: Store(services, String)) -> Memory(services, String) {
///   memory(
///     name: "notes",
///     schema: string_schema(),
///     to_json: string,
///     describe: identity,
///   )
///   |> set_store(store)
///   |> set_audience(owner_audience)
/// }
///
/// pub fn round_trip(
///   definition: Memory(services, String),
///   note: String,
/// ) -> Result(String, Error(AgentError)) {
///   let encoded = serialize_item(definition, note)
///   parse_item(definition, encoded)
/// }
///
/// pub fn record(
///   definition: Memory(services, String),
///   note: String,
///   source: Origin,
/// ) -> Result(Nil, Error(AgentError)) {
///   save_item(definition, note, origin: source)
/// }
///
/// pub fn preview(definition: Memory(services, String), note: String) -> String {
///   item_to_text(definition, note)
/// }
/// ```
pub fn serialize_item(memory: Memory(services, item), item: item) -> String {
  to_string(memory.collection.definition.writer(item))
}

/// Read a stored value through its registered schema.
///
/// ### Declare an owner-scoped memory <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/typed_memory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Origin}
/// import dream_agent/memory.{
///   type Memory, type Store, item_to_text, memory, owner_audience, parse_item,
///   save_item, serialize_item, set_audience, set_store,
/// }
/// import dream_agent/schema.{string_schema}
/// import dream_errors.{type Error}
/// import gleam/function.{identity}
/// import gleam/json.{string}
///
/// pub fn notes(store: Store(services, String)) -> Memory(services, String) {
///   memory(
///     name: "notes",
///     schema: string_schema(),
///     to_json: string,
///     describe: identity,
///   )
///   |> set_store(store)
///   |> set_audience(owner_audience)
/// }
///
/// pub fn round_trip(
///   definition: Memory(services, String),
///   note: String,
/// ) -> Result(String, Error(AgentError)) {
///   let encoded = serialize_item(definition, note)
///   parse_item(definition, encoded)
/// }
///
/// pub fn record(
///   definition: Memory(services, String),
///   note: String,
///   source: Origin,
/// ) -> Result(Nil, Error(AgentError)) {
///   save_item(definition, note, origin: source)
/// }
///
/// pub fn preview(definition: Memory(services, String), note: String) -> String {
///   item_to_text(definition, note)
/// }
/// ```
pub fn parse_item(
  memory: Memory(services, item),
  encoded: String,
) -> Result(item, Error(AgentError)) {
  parse_input(encoded, using: memory.collection.definition.schema)
}

/// Prepare text only for an already authorized use.
///
/// ### Declare an owner-scoped memory <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/typed_memory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Origin}
/// import dream_agent/memory.{
///   type Memory, type Store, item_to_text, memory, owner_audience, parse_item,
///   save_item, serialize_item, set_audience, set_store,
/// }
/// import dream_agent/schema.{string_schema}
/// import dream_errors.{type Error}
/// import gleam/function.{identity}
/// import gleam/json.{string}
///
/// pub fn notes(store: Store(services, String)) -> Memory(services, String) {
///   memory(
///     name: "notes",
///     schema: string_schema(),
///     to_json: string,
///     describe: identity,
///   )
///   |> set_store(store)
///   |> set_audience(owner_audience)
/// }
///
/// pub fn round_trip(
///   definition: Memory(services, String),
///   note: String,
/// ) -> Result(String, Error(AgentError)) {
///   let encoded = serialize_item(definition, note)
///   parse_item(definition, encoded)
/// }
///
/// pub fn record(
///   definition: Memory(services, String),
///   note: String,
///   source: Origin,
/// ) -> Result(Nil, Error(AgentError)) {
///   save_item(definition, note, origin: source)
/// }
///
/// pub fn preview(definition: Memory(services, String), note: String) -> String {
///   item_to_text(definition, note)
/// }
/// ```
pub fn item_to_text(memory: Memory(services, item), item: item) -> String {
  memory.collection.definition.describe(item)
}

/// Forward the original item, evaluated audience and source in one operation.
///
/// ### Declare an owner-scoped memory <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/typed_memory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Origin}
/// import dream_agent/memory.{
///   type Memory, type Store, item_to_text, memory, owner_audience, parse_item,
///   save_item, serialize_item, set_audience, set_store,
/// }
/// import dream_agent/schema.{string_schema}
/// import dream_errors.{type Error}
/// import gleam/function.{identity}
/// import gleam/json.{string}
///
/// pub fn notes(store: Store(services, String)) -> Memory(services, String) {
///   memory(
///     name: "notes",
///     schema: string_schema(),
///     to_json: string,
///     describe: identity,
///   )
///   |> set_store(store)
///   |> set_audience(owner_audience)
/// }
///
/// pub fn round_trip(
///   definition: Memory(services, String),
///   note: String,
/// ) -> Result(String, Error(AgentError)) {
///   let encoded = serialize_item(definition, note)
///   parse_item(definition, encoded)
/// }
///
/// pub fn record(
///   definition: Memory(services, String),
///   note: String,
///   source: Origin,
/// ) -> Result(Nil, Error(AgentError)) {
///   save_item(definition, note, origin: source)
/// }
///
/// pub fn preview(definition: Memory(services, String), note: String) -> String {
///   item_to_text(definition, note)
/// }
/// ```
pub fn save_item(
  memory: Memory(services, item),
  item: item,
  origin origin: Origin,
) -> Result(Nil, Error(AgentError)) {
  memory.collection.store.save(item, memory.select(item), origin)
}

/// Materialize only the store's registered operations.
@internal
pub fn get_memory_tools(
  memory: Memory(services, item),
) -> List(Tool(services)) {
  memory.collection.store.tools()
}

@internal
pub fn get_memory_sources(
  origin: Origin,
  org: String,
) -> Result(List(Source), Error(AgentError)) {
  case origin {
    Untraceable | Derived(_, []) ->
      Error(create_denial("Unverified memory origin"))
    Original(source) -> validate_sources(source, [], org)
    Derived(source, inputs) -> validate_sources(source, inputs, org)
  }
}

@internal
pub fn load_items(
  memory: Memory(services, item),
  search: Search,
  readers: AudienceAccess,
) -> Result(List(Sourced(item)), Error(AgentError)) {
  use organization <- try(require_organization(readers))
  use items <- try(memory.collection.store.find(search, readers))
  use Nil <- try(try_each(items, validate_origin(_, organization)))
  Ok(items)
}

fn validate_origin(row: Sourced(item), organization) {
  use _ <- try(get_memory_sources(row.origin, organization))
  Ok(Nil)
}

fn validate_sources(source: Source, inputs, org) {
  case valid_sources(source, inputs, org) {
    True -> Ok([source, ..inputs])
    False -> Error(create_denial("Invalid memory source"))
  }
}

fn valid_sources(source: Source, inputs, org) {
  source.organization == org && all(inputs, valid_dependency(_, source))
}

fn valid_dependency(input: Source, source: Source) {
  input.organization == source.organization && input != source
}
