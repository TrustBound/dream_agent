//// Discover tool descriptions without transferring execution authority.

import dream_access.{type AudienceAccess}
import dream_agent/access.{
  type ToolBinding, type ToolRef, get_skill_tools, get_tool,
}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type Sourced, require_organization}
import dream_agent/memory.{type Search, type Store, Search}
import dream_agent/provider.{type ToolDefinition}
import dream_agent/schema.{string_schema}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolFailure, type ToolOutput, ToolFailure,
  get_definition, json_output, set_read_only, tool,
}
import dream_errors.{type Error}
import gleam/json.{array, object, string}
import gleam/list.{map, try_map}
import gleam/result.{replace_error, try}
import gleam/set.{from_list}

/// Bind a reader-filtered reference index to the tools this session may see.
pub type Catalog(services) {
  /// Each registered identity represents one local handler.
  Catalog(store: Store(services, ToolRef), offered: List(ToolBinding(services)))
}

/// Search the store once. Preserve registry order and disregard unregistered IDs.
/// Check each binding again at invocation with the actual arguments.
///
/// ### Discover registered tools <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/search_catalog.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/access.{type ToolBinding, type ToolRef}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/memory.{type Store, Search}
/// import dream_agent/tool.{type Tool, type ToolCall}
/// import dream_agent/tool_search.{
///   type Catalog, Catalog, create_search_tool, find_matches,
/// }
/// import dream_errors.{type Error}
///
/// pub fn catalog(
///   store: Store(services, ToolRef),
///   offered: List(ToolBinding(services)),
/// ) -> Catalog(services) {
///   Catalog(store, offered)
/// }
///
/// pub fn discovery(
///   load: fn(ToolCall, services) ->
///     Result(#(Catalog(services), AudienceAccess), Error(AgentError)),
/// ) -> Tool(services) {
///   create_search_tool(load)
/// }
///
/// pub fn matches(
///   index: Catalog(services),
///   query: String,
///   readers: AudienceAccess,
/// ) -> Result(List(ToolBinding(services)), Error(AgentError)) {
///   find_matches(index, Search(query), for: readers)
/// }
/// ```
pub fn find_matches(
  catalog: Catalog(services),
  search: Search,
  for readers: AudienceAccess,
) -> Result(List(ToolBinding(services)), Error(AgentError)) {
  use _ <- try(require_organization(readers))
  use rows <- try(catalog.store.find(search, readers))
  let selected = from_list(map(rows, get_reference))
  Ok(get_skill_tools(catalog.offered, allowed: selected))
}

/// Load the current registry and reader authority for each search.
/// Only public names and descriptions reach the model.
///
/// ### Discover registered tools <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/search_catalog.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/access.{type ToolBinding, type ToolRef}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/memory.{type Store, Search}
/// import dream_agent/tool.{type Tool, type ToolCall}
/// import dream_agent/tool_search.{
///   type Catalog, Catalog, create_search_tool, find_matches,
/// }
/// import dream_errors.{type Error}
///
/// pub fn catalog(
///   store: Store(services, ToolRef),
///   offered: List(ToolBinding(services)),
/// ) -> Catalog(services) {
///   Catalog(store, offered)
/// }
///
/// pub fn discovery(
///   load: fn(ToolCall, services) ->
///     Result(#(Catalog(services), AudienceAccess), Error(AgentError)),
/// ) -> Tool(services) {
///   create_search_tool(load)
/// }
///
/// pub fn matches(
///   index: Catalog(services),
///   query: String,
///   readers: AudienceAccess,
/// ) -> Result(List(ToolBinding(services)), Error(AgentError)) {
///   find_matches(index, Search(query), for: readers)
/// }
/// ```
pub fn create_search_tool(
  load: fn(ToolCall, services) ->
    Result(#(Catalog(services), AudienceAccess), Error(AgentError)),
) -> Tool(services) {
  tool(
    name: "tool_search",
    description: "Find available tools by search text.",
    input: string_schema(),
    run: fn(query, call, services) {
      handle_search(query, call, services, load)
    },
  )
  |> set_read_only
}

fn get_reference(row: Sourced(ToolRef)) {
  row.value
}

fn handle_search(
  query,
  call,
  services,
  load,
) -> Result(ToolOutput, ToolFailure) {
  // The typed find_matches path retains details for authorized callers.
  // The public model output cannot disclose a store or policy error.
  use items <- try(replace_error(
    load_descriptions(query, call, services, load),
    ToolFailure("Tool search unavailable"),
  ))
  Ok(json_output(array(items, describe_tool)))
}

fn load_descriptions(query, call, services, load) {
  use #(catalog, readers) <- try(load(call, services))
  use bindings <- try(find_matches(catalog, Search(query), for: readers))
  try_map(bindings, load_definition)
}

fn load_definition(binding) {
  get_definition(get_tool(binding))
}

fn describe_tool(definition: ToolDefinition) {
  object([
    #("name", string(definition.name)),
    #("description", string(definition.description)),
  ])
}
