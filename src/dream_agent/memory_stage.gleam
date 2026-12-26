//// Typed search and writes run inside the harness's single transaction.
//// Bind the store and journal to that same transaction. Roll back both on
//// any error, including a denied item or an unsuccessful receipt write.

import dream_access.{type AgentRef, type AudienceAccess, get_agent_id}
import dream_agent/agent.{
  type Agent, type AgentBinding, create_binding, create_workflow_agent,
}
import dream_agent/config.{
  type Definition, type Pin, Pin, add_stage, parse_output,
}
import dream_agent/error.{type AgentError}
import dream_agent/history.{
  type Origin, type Sourced, create_denial, require_organization,
}
import dream_agent/internal/agent/contract.{create_contract}
import dream_agent/memory.{
  type Memory, Search, get_memory_sources, load_items, save_item,
}
import dream_agent/workflow.{type StepKey}
import dream_errors.{type Error}
import dream_uuid.{to_string as uuid_to_string}
import gleam/json.{to_string}
import gleam/list.{length, map, strict_zip, try_each}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

/// Identify the requested operation, even for a single-element bulk save.
pub type Operation {
  /// Search text is carried by the encoded input.
  Lookup
  /// One value.
  SaveOne
  /// Ordered values.
  SaveMany
}

/// Compare the pinned stage and removable input before using a receipt.
pub type Invocation {
  /// Sources identify each write in input order.
  Invocation(
    key: StepKey,
    pin: Pin,
    operation: Operation,
    input: String,
    sources: List(Origin),
  )
}

/// Store the body under the same access and deletion rules as the values.
pub type Receipt {
  /// Keep the exact origin of each result.
  Receipt(invocation: Invocation, body: String, origins: List(Origin))
}

/// Acquire the step lock before reading. Check current access to the
/// operation and all receipt sources inside the transaction on every call.
pub type Journal {
  /// Return None only for a genuinely new step. Removal or denial is an error.
  Journal(
    lock: fn(Invocation, AudienceAccess) ->
      Result(Option(Receipt), Error(AgentError)),
    record: fn(Receipt) -> Result(Nil, Error(AgentError)),
  )
}

/// A registered stage with a typed result and a versioned wire contract.
pub opaque type Line(services, input, output) {
  /// Keep the stage pure until run_step is called by the harness.
  Line(
    pin: Pin,
    operation: Operation,
    definition: Definition(input, output),
    count: fn(output) -> Int,
    execute: fn(input, List(Origin), AudienceAccess) ->
      Result(#(output, List(Origin)), Error(AgentError)),
  )
}

/// Define a search that returns typed values with a parallel source list.
///
/// ### Compose search and save stages <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/memory_lines.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef, type AudienceAccess}
/// import dream_agent/agent.{type Agent, type AgentBinding, agent}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Origin}
/// import dream_agent/memory.{type Memory}
/// import dream_agent/memory_stage.{
///   type Journal, type Line, add_memory_stage, create_bulk_line,
///   create_memory_binding, find, remember, run_step,
/// }
/// import dream_agent/workflow.{type StepKey}
/// import dream_errors.{type Error}
///
/// pub fn copy_notes(
///   source: Memory(services, item),
///   target: Memory(services, item),
///   lookup: AgentRef,
///   save: AgentRef,
///   read: Definition(String, List(item)),
///   write: Definition(List(item), List(item)),
/// ) -> Agent(services, String, List(item)) {
///   let search = find(source, reference: lookup, definition: read)
///   let copy = create_bulk_line(target, reference: save, definition: write)
///   agent(name: "copy")
///   |> add_memory_stage(search)
///   |> add_memory_stage(copy)
/// }
///
/// pub fn save_note(
///   memory: Memory(services, item),
///   reference: AgentRef,
///   definition: Definition(item, item),
/// ) -> Line(services, item, item) {
///   remember(memory, reference:, definition:)
/// }
///
/// pub fn binding(
///   line: Line(services, input, output),
/// ) -> AgentBinding(services, input, output) {
///   create_memory_binding(line)
/// }
///
/// pub fn execute(
///   line: Line(services, input, output),
///   key: StepKey,
///   value: input,
///   sources: List(Origin),
///   readers: AudienceAccess,
///   journal: Journal,
/// ) -> Result(#(output, List(Origin)), Error(AgentError)) {
///   run_step(line, key:, input: value, sources:, for: readers, journal:)
/// }
/// ```
pub fn find(
  memory: Memory(services, item),
  reference reference: AgentRef,
  definition definition: Definition(String, List(item)),
) -> Line(services, String, List(item)) {
  Line(
    Pin(reference, definition.version),
    Lookup,
    definition,
    length,
    fn(query, sources, access) { load_values(memory, query, sources, access) },
  )
}

/// Save one value using the collection's declared audience.
///
/// ### Compose search and save stages <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/memory_lines.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef, type AudienceAccess}
/// import dream_agent/agent.{type Agent, type AgentBinding, agent}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Origin}
/// import dream_agent/memory.{type Memory}
/// import dream_agent/memory_stage.{
///   type Journal, type Line, add_memory_stage, create_bulk_line,
///   create_memory_binding, find, remember, run_step,
/// }
/// import dream_agent/workflow.{type StepKey}
/// import dream_errors.{type Error}
///
/// pub fn copy_notes(
///   source: Memory(services, item),
///   target: Memory(services, item),
///   lookup: AgentRef,
///   save: AgentRef,
///   read: Definition(String, List(item)),
///   write: Definition(List(item), List(item)),
/// ) -> Agent(services, String, List(item)) {
///   let search = find(source, reference: lookup, definition: read)
///   let copy = create_bulk_line(target, reference: save, definition: write)
///   agent(name: "copy")
///   |> add_memory_stage(search)
///   |> add_memory_stage(copy)
/// }
///
/// pub fn save_note(
///   memory: Memory(services, item),
///   reference: AgentRef,
///   definition: Definition(item, item),
/// ) -> Line(services, item, item) {
///   remember(memory, reference:, definition:)
/// }
///
/// pub fn binding(
///   line: Line(services, input, output),
/// ) -> AgentBinding(services, input, output) {
///   create_memory_binding(line)
/// }
///
/// pub fn execute(
///   line: Line(services, input, output),
///   key: StepKey,
///   value: input,
///   sources: List(Origin),
///   readers: AudienceAccess,
///   journal: Journal,
/// ) -> Result(#(output, List(Origin)), Error(AgentError)) {
///   run_step(line, key:, input: value, sources:, for: readers, journal:)
/// }
/// ```
pub fn remember(
  memory: Memory(services, item),
  reference reference: AgentRef,
  definition definition: Definition(item, item),
) -> Line(services, item, item) {
  Line(
    Pin(reference, definition.version),
    SaveOne,
    definition,
    count_single,
    fn(value, sources, access) {
      save_values(memory, [value], sources, access, value)
    },
  )
}

/// Save each value with its matching source in one transaction.
///
/// ### Compose search and save stages <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/memory_lines.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef, type AudienceAccess}
/// import dream_agent/agent.{type Agent, type AgentBinding, agent}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Origin}
/// import dream_agent/memory.{type Memory}
/// import dream_agent/memory_stage.{
///   type Journal, type Line, add_memory_stage, create_bulk_line,
///   create_memory_binding, find, remember, run_step,
/// }
/// import dream_agent/workflow.{type StepKey}
/// import dream_errors.{type Error}
///
/// pub fn copy_notes(
///   source: Memory(services, item),
///   target: Memory(services, item),
///   lookup: AgentRef,
///   save: AgentRef,
///   read: Definition(String, List(item)),
///   write: Definition(List(item), List(item)),
/// ) -> Agent(services, String, List(item)) {
///   let search = find(source, reference: lookup, definition: read)
///   let copy = create_bulk_line(target, reference: save, definition: write)
///   agent(name: "copy")
///   |> add_memory_stage(search)
///   |> add_memory_stage(copy)
/// }
///
/// pub fn save_note(
///   memory: Memory(services, item),
///   reference: AgentRef,
///   definition: Definition(item, item),
/// ) -> Line(services, item, item) {
///   remember(memory, reference:, definition:)
/// }
///
/// pub fn binding(
///   line: Line(services, input, output),
/// ) -> AgentBinding(services, input, output) {
///   create_memory_binding(line)
/// }
///
/// pub fn execute(
///   line: Line(services, input, output),
///   key: StepKey,
///   value: input,
///   sources: List(Origin),
///   readers: AudienceAccess,
///   journal: Journal,
/// ) -> Result(#(output, List(Origin)), Error(AgentError)) {
///   run_step(line, key:, input: value, sources:, for: readers, journal:)
/// }
/// ```
pub fn create_bulk_line(
  memory: Memory(services, item),
  reference reference: AgentRef,
  definition definition: Definition(List(item), List(item)),
) -> Line(services, List(item), List(item)) {
  Line(
    Pin(reference, definition.version),
    SaveMany,
    definition,
    length,
    fn(values, sources, access) {
      save_values(memory, values, sources, access, values)
    },
  )
}

/// Register this exact binding and definition with the stage registry.
///
/// ### Compose search and save stages <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/memory_lines.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef, type AudienceAccess}
/// import dream_agent/agent.{type Agent, type AgentBinding, agent}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Origin}
/// import dream_agent/memory.{type Memory}
/// import dream_agent/memory_stage.{
///   type Journal, type Line, add_memory_stage, create_bulk_line,
///   create_memory_binding, find, remember, run_step,
/// }
/// import dream_agent/workflow.{type StepKey}
/// import dream_errors.{type Error}
///
/// pub fn copy_notes(
///   source: Memory(services, item),
///   target: Memory(services, item),
///   lookup: AgentRef,
///   save: AgentRef,
///   read: Definition(String, List(item)),
///   write: Definition(List(item), List(item)),
/// ) -> Agent(services, String, List(item)) {
///   let search = find(source, reference: lookup, definition: read)
///   let copy = create_bulk_line(target, reference: save, definition: write)
///   agent(name: "copy")
///   |> add_memory_stage(search)
///   |> add_memory_stage(copy)
/// }
///
/// pub fn save_note(
///   memory: Memory(services, item),
///   reference: AgentRef,
///   definition: Definition(item, item),
/// ) -> Line(services, item, item) {
///   remember(memory, reference:, definition:)
/// }
///
/// pub fn binding(
///   line: Line(services, input, output),
/// ) -> AgentBinding(services, input, output) {
///   create_memory_binding(line)
/// }
///
/// pub fn execute(
///   line: Line(services, input, output),
///   key: StepKey,
///   value: input,
///   sources: List(Origin),
///   readers: AudienceAccess,
///   journal: Journal,
/// ) -> Result(#(output, List(Origin)), Error(AgentError)) {
///   run_step(line, key:, input: value, sources:, for: readers, journal:)
/// }
/// ```
pub fn create_memory_binding(
  line: Line(services, input, output),
) -> AgentBinding(services, input, output) {
  let name = "memory." <> uuid_to_string(get_agent_id(line.pin.agent))
  create_workflow_agent(name, create_contract(line, Nil))
  |> create_binding(reference: line.pin.agent)
}

/// Link the versioned operation into the existing typed stage planner.
///
/// ### Compose search and save stages <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/memory_lines.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef, type AudienceAccess}
/// import dream_agent/agent.{type Agent, type AgentBinding, agent}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Origin}
/// import dream_agent/memory.{type Memory}
/// import dream_agent/memory_stage.{
///   type Journal, type Line, add_memory_stage, create_bulk_line,
///   create_memory_binding, find, remember, run_step,
/// }
/// import dream_agent/workflow.{type StepKey}
/// import dream_errors.{type Error}
///
/// pub fn copy_notes(
///   source: Memory(services, item),
///   target: Memory(services, item),
///   lookup: AgentRef,
///   save: AgentRef,
///   read: Definition(String, List(item)),
///   write: Definition(List(item), List(item)),
/// ) -> Agent(services, String, List(item)) {
///   let search = find(source, reference: lookup, definition: read)
///   let copy = create_bulk_line(target, reference: save, definition: write)
///   agent(name: "copy")
///   |> add_memory_stage(search)
///   |> add_memory_stage(copy)
/// }
///
/// pub fn save_note(
///   memory: Memory(services, item),
///   reference: AgentRef,
///   definition: Definition(item, item),
/// ) -> Line(services, item, item) {
///   remember(memory, reference:, definition:)
/// }
///
/// pub fn binding(
///   line: Line(services, input, output),
/// ) -> AgentBinding(services, input, output) {
///   create_memory_binding(line)
/// }
///
/// pub fn execute(
///   line: Line(services, input, output),
///   key: StepKey,
///   value: input,
///   sources: List(Origin),
///   readers: AudienceAccess,
///   journal: Journal,
/// ) -> Result(#(output, List(Origin)), Error(AgentError)) {
///   run_step(line, key:, input: value, sources:, for: readers, journal:)
/// }
/// ```
pub fn add_memory_stage(
  agent: Agent(services, input, middle),
  line: Line(services, middle, output),
) -> Agent(services, input, output) {
  add_stage(agent, create_memory_binding(line), definition: line.definition)
}

/// Invoke in the transaction owning both journal and store.
///
/// ### Compose search and save stages <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/memory_lines.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef, type AudienceAccess}
/// import dream_agent/agent.{type Agent, type AgentBinding, agent}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Origin}
/// import dream_agent/memory.{type Memory}
/// import dream_agent/memory_stage.{
///   type Journal, type Line, add_memory_stage, create_bulk_line,
///   create_memory_binding, find, remember, run_step,
/// }
/// import dream_agent/workflow.{type StepKey}
/// import dream_errors.{type Error}
///
/// pub fn copy_notes(
///   source: Memory(services, item),
///   target: Memory(services, item),
///   lookup: AgentRef,
///   save: AgentRef,
///   read: Definition(String, List(item)),
///   write: Definition(List(item), List(item)),
/// ) -> Agent(services, String, List(item)) {
///   let search = find(source, reference: lookup, definition: read)
///   let copy = create_bulk_line(target, reference: save, definition: write)
///   agent(name: "copy")
///   |> add_memory_stage(search)
///   |> add_memory_stage(copy)
/// }
///
/// pub fn save_note(
///   memory: Memory(services, item),
///   reference: AgentRef,
///   definition: Definition(item, item),
/// ) -> Line(services, item, item) {
///   remember(memory, reference:, definition:)
/// }
///
/// pub fn binding(
///   line: Line(services, input, output),
/// ) -> AgentBinding(services, input, output) {
///   create_memory_binding(line)
/// }
///
/// pub fn execute(
///   line: Line(services, input, output),
///   key: StepKey,
///   value: input,
///   sources: List(Origin),
///   readers: AudienceAccess,
///   journal: Journal,
/// ) -> Result(#(output, List(Origin)), Error(AgentError)) {
///   run_step(line, key:, input: value, sources:, for: readers, journal:)
/// }
/// ```
pub fn run_step(
  line: Line(services, input, output),
  key key: StepKey,
  input value: input,
  sources sources: List(Origin),
  for readers: AudienceAccess,
  journal journal: Journal,
) -> Result(#(output, List(Origin)), Error(AgentError)) {
  use org <- try(require_organization(readers))
  use Nil <- try(require_scope(key, org))
  let body = to_string(line.definition.input.encode(value))
  let request = Invocation(key, line.pin, line.operation, body, sources)
  use prior <- try(journal.lock(request, readers))
  case prior {
    Some(receipt) -> restore_result(line, request, receipt)
    None -> {
      use #(result, origins) <- try(line.execute(value, sources, readers))
      let encoded = to_string(line.definition.output.encode(result))
      let receipt = Receipt(request, encoded, origins)
      use restored <- try(restore_result(line, request, receipt))
      use Nil <- try(journal.record(receipt))
      Ok(restored)
    }
  }
}

fn count_single(_) {
  1
}

fn require_scope(key: StepKey, org) {
  case key.organization == org {
    True -> Ok(Nil)
    False -> Error(create_denial("Memory step belongs to another organization"))
  }
}

fn restore_result(
  line: Line(services, input, output),
  request: Invocation,
  receipt: Receipt,
) {
  case request == receipt.invocation {
    False -> Error(create_denial("Memory step changed"))
    True -> {
      use result <- try(parse_output(receipt.body, line.definition.output))
      use Nil <- try(
        try_each(receipt.origins, validate_source(_, request.key.organization)),
      )
      validate_result(request, receipt.origins, result, line.count(result))
    }
  }
}

fn validate_result(request: Invocation, origins, result, count) {
  case has_expected_sources(request, origins), count == length(origins) {
    True, True -> Ok(#(result, origins))
    _, _ -> Error(create_denial("Memory receipt sources changed"))
  }
}

fn load_values(memory, query, sources, access) {
  case sources {
    [] -> {
      use rows <- try(load_items(memory, Search(query), access))
      Ok(#(map(rows, get_value), map(rows, get_origin)))
    }
    _ -> Error(create_denial("Search sources come from stored items"))
  }
}

fn get_origin(row: Sourced(item)) {
  row.origin
}

fn get_value(row: Sourced(item)) {
  row.value
}

fn save_values(memory, values, sources, access, result) {
  use org <- try(require_organization(access))
  use Nil <- try(try_each(sources, validate_source(_, org)))
  case strict_zip(values, sources) {
    Error(Nil) -> Error(create_denial("Each saved value requires a source"))
    Ok(pairs) -> {
      use Nil <- try(try_each(pairs, save_value(memory, _)))
      Ok(#(result, sources))
    }
  }
}

fn validate_source(origin, org) {
  use _ <- try(get_memory_sources(origin, org))
  Ok(Nil)
}

fn save_value(memory, pair: #(item, Origin)) {
  save_item(memory, pair.0, origin: pair.1)
}

fn has_expected_sources(request: Invocation, origins) -> Bool {
  case request.operation {
    Lookup -> request.sources == []
    SaveOne | SaveMany -> request.sources == origins
  }
}
