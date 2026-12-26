//// Process-local test store. Bind fresh authorization for each operation.
//// Search only values admitted for every reader and their source chain.
//// Keep callbacks pure, independent of this store and free of private logs.

import dream_access.{type AudienceAccess}
import dream_agent/access.{
  type ReaderColumns, NoRows, RequireAll, audience_to_predicate,
}
import dream_agent/error.{type AgentError}
import dream_agent/history.{
  type Source, type Sourced, Sourced, create_denial, require_organization,
}
import dream_agent/identity.{type RunId}
import dream_agent/memory.{
  type Audience, type Search, type Store, Everyone, Owner, Roles, Store,
  get_memory_sources,
}
import dream_agent/tool.{type Tool}
import dream_errors.{type Error}
import gleam/erlang/process.{
  type Down, type Pid, type Selector, type Subject, demonitor_process, monitor,
  new_selector, new_subject, receive_forever, select, select_specific_monitor,
  selector_receive_forever, self, send, spawn_unlinked,
}
import gleam/list.{all, any, contains, length, map, partition, reverse}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

/// Share this collection only within the trusted harness.
pub opaque type Collection(item) {
  Collection(pid: Pid, inbox: Subject(Command(item)), run: Option(RunId))
}

/// A collection partition selected by trusted execution identity.
pub type RunMemory(item) {
  /// Source identity and execution scope are independent.
  RunMemory(collection: Collection(item), run: RunId)
}

type Row(item) {
  Row(
    organization: String,
    owner: Option(String),
    audience: Audience,
    run: Option(RunId),
    item: Sourced(item),
    sources: List(Source),
  )
}

type Rules(item) {
  Rules(
    matches: fn(Search, item) -> Bool,
    visible: fn(Source, AudienceAccess) -> Bool,
  )
}

type Query {
  Query(
    search: Search,
    access: AudienceAccess,
    readers: List(ReaderColumns),
    run: Option(RunId),
  )
}

type Command(item) {
  Save(Row(item), Subject(Result(Nil, Error(AgentError))))
  Find(Query, Subject(Result(List(Sourced(item)), Error(AgentError))))
  Forget(Query, Subject(Result(Int, Error(AgentError))))
  Close
}

/// Bind all three operations and the tool factory to the current run.
///
/// ### Bind memory for the active run <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_store.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/identity.{type RunId}
/// import dream_agent/memory.{type Store}
/// import dream_agent/store/in_memory.{type Collection, RunMemory, create_run_store}
/// import dream_agent/tool.{type Tool}
/// import dream_agent/workflow.{type StepKey}
///
/// pub fn stage_store(
///   collection: Collection(item),
///   key: StepKey,
///   writer: AudienceAccess,
///   tools: fn(RunId) -> List(Tool(services)),
/// ) -> Store(services, item) {
///   create_run_store(RunMemory(collection, key.run), writer:, tools:)
/// }
/// ```
pub fn create_run_store(
  memory: RunMemory(item),
  writer writer: AudienceAccess,
  tools tools: fn(RunId) -> List(Tool(services)),
) -> Store(services, item) {
  let run = memory.run
  let collection = Collection(..memory.collection, run: Some(run))
  create_in_memory_store(collection, writer:, tools: fn() { tools(run) })
}

/// Create a collection owned by this process. Supply current source checks
/// for the complete audience and a search predicate for authorized items.
///
/// ### Bind a local collection to a writer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/local_store.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/history.{type Source}
/// import dream_agent/memory.{type Search, type Store}
/// import dream_agent/store/in_memory.{
///   type Collection, create_in_memory_store, start_collection, stop_collection,
/// }
/// import dream_agent/tool.{type Tool}
///
/// pub fn collection(
///   matches: fn(Search, String) -> Bool,
///   visible: fn(Source, AudienceAccess) -> Bool,
/// ) -> Collection(String) {
///   start_collection(matches:, visible:)
/// }
///
/// pub fn notes(
///   collection: Collection(String),
///   writer: AudienceAccess,
///   tools: fn() -> List(Tool(services)),
/// ) -> Store(services, String) {
///   create_in_memory_store(collection, writer:, tools:)
/// }
///
/// pub fn close(collection: Collection(String)) -> Nil {
///   stop_collection(collection)
/// }
/// ```
pub fn start_collection(
  matches matches: fn(Search, item) -> Bool,
  visible visible: fn(Source, AudienceAccess) -> Bool,
) -> Collection(item) {
  let owner = self()
  let ready = new_subject()
  let rules = Rules(matches, visible)
  let pid = spawn_unlinked(fn() { initialize(owner, ready, rules) })
  Collection(pid, receive_forever(ready), None)
}

/// Supply the access decision for the write and the tools of this collection.
/// Find and forget each require their own current authorization.
///
/// ### Bind a local collection to a writer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/local_store.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/history.{type Source}
/// import dream_agent/memory.{type Search, type Store}
/// import dream_agent/store/in_memory.{
///   type Collection, create_in_memory_store, start_collection, stop_collection,
/// }
/// import dream_agent/tool.{type Tool}
///
/// pub fn collection(
///   matches: fn(Search, String) -> Bool,
///   visible: fn(Source, AudienceAccess) -> Bool,
/// ) -> Collection(String) {
///   start_collection(matches:, visible:)
/// }
///
/// pub fn notes(
///   collection: Collection(String),
///   writer: AudienceAccess,
///   tools: fn() -> List(Tool(services)),
/// ) -> Store(services, String) {
///   create_in_memory_store(collection, writer:, tools:)
/// }
///
/// pub fn close(collection: Collection(String)) -> Nil {
///   stop_collection(collection)
/// }
/// ```
pub fn create_in_memory_store(
  collection: Collection(item),
  writer writer: AudienceAccess,
  tools tools: fn() -> List(Tool(services)),
) -> Store(services, item) {
  Store(
    fn(search, access) { find_items(collection, search, access) },
    fn(value, audience, origin) {
      save_row(collection, writer, value, audience, origin)
    },
    fn(search, access) { forget_items(collection, search, access) },
    tools,
  )
}

/// Release the test collection. Owner exit also stops the process.
///
/// ### Bind a local collection to a writer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/local_store.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/history.{type Source}
/// import dream_agent/memory.{type Search, type Store}
/// import dream_agent/store/in_memory.{
///   type Collection, create_in_memory_store, start_collection, stop_collection,
/// }
/// import dream_agent/tool.{type Tool}
///
/// pub fn collection(
///   matches: fn(Search, String) -> Bool,
///   visible: fn(Source, AudienceAccess) -> Bool,
/// ) -> Collection(String) {
///   start_collection(matches:, visible:)
/// }
///
/// pub fn notes(
///   collection: Collection(String),
///   writer: AudienceAccess,
///   tools: fn() -> List(Tool(services)),
/// ) -> Store(services, String) {
///   create_in_memory_store(collection, writer:, tools:)
/// }
///
/// pub fn close(collection: Collection(String)) -> Nil {
///   stop_collection(collection)
/// }
/// ```
pub fn stop_collection(collection: Collection(item)) -> Nil {
  send(collection.inbox, Close)
}

fn initialize(owner, ready, rules) {
  let inbox = new_subject()
  let selector =
    new_selector()
    |> select(inbox)
    |> select_specific_monitor(monitor(owner), handle_owner_exit)
  send(ready, inbox)
  run_store(selector, rules, [])
}

fn handle_owner_exit(_down: Down) {
  Close
}

fn run_store(selector: Selector(Command(item)), rules, rows) {
  case selector_receive_forever(selector) {
    Close -> Nil
    Save(row, reply) -> handle_save(selector, rules, rows, row, reply)
    Find(query, reply) -> handle_find(selector, rules, rows, query, reply)
    Forget(query, reply) -> handle_forget(selector, rules, rows, query, reply)
  }
}

fn handle_save(selector, rules, rows, row, reply) {
  send(reply, Ok(Nil))
  run_store(selector, rules, [row, ..rows])
}

fn handle_find(selector, rules, rows, query, reply) {
  let #(matches, _) = partition(rows, match_row(_, query, rules))
  send(reply, Ok(map(reverse(matches), get_item)))
  run_store(selector, rules, rows)
}

fn handle_forget(selector, rules, rows, query, reply) {
  let #(matches, remaining) = partition(rows, match_row(_, query, rules))
  send(reply, Ok(length(matches)))
  run_store(selector, rules, remaining)
}

fn get_item(row: Row(item)) {
  row.item
}

fn find_items(collection: Collection(item), search, access) {
  use query <- try(create_query(search, access, collection.run))
  let reply = new_subject()
  run_command(collection, Find(query, reply), reply)
}

fn forget_items(collection: Collection(item), search, access) {
  use query <- try(create_query(search, access, collection.run))
  let reply = new_subject()
  run_command(collection, Forget(query, reply), reply)
}

fn create_query(search, access, run) {
  use #(first, rest) <- try(get_readers(access))
  Ok(Query(search, access, [first, ..rest], run))
}

fn get_readers(access) {
  case audience_to_predicate(access) {
    NoRows(reason) -> Error(create_denial(reason))
    RequireAll(first, rest) -> {
      use _ <- try(require_organization(access))
      Ok(#(first, rest))
    }
  }
}

fn save_row(collection: Collection(item), writer, value, audience, origin) {
  use #(first, _) <- try(get_readers(writer))
  use sources <- try(get_memory_sources(origin, first.organization))
  let reply = new_subject()
  let row =
    Row(
      first.organization,
      first.person_id,
      audience,
      collection.run,
      Sourced(origin, value),
      sources,
    )
  run_command(collection, Save(row, reply), reply)
}

fn match_row(row: Row(item), query: Query, rules: Rules(item)) {
  is_visible(row, query, rules) && rules.matches(query.search, row.item.value)
}

fn is_visible(row: Row(item), query: Query, rules: Rules(item)) -> Bool {
  row.run == query.run && has_access(row, query, rules)
}

fn has_access(row: Row(item), query: Query, rules: Rules(item)) -> Bool {
  all(query.readers, allowed(_, row))
  && all(row.sources, rules.visible(_, query.access))
}

fn allowed(reader: ReaderColumns, row: Row(item)) {
  reader.organization == row.organization && matches_owner(reader, row)
}

fn matches_owner(reader: ReaderColumns, row: Row(item)) {
  let owns = is_owner(reader.person_id, row.owner)
  has_scope(reader.must_own, owns) && admits(row.audience, owns, reader.roles)
}

fn has_scope(required, owns) -> Bool {
  !required || owns
}

fn is_owner(person, owner) -> Bool {
  person != None && person == owner
}

fn admits(audience, owns, roles) {
  case audience {
    Everyone -> True
    Owner -> owns
    Roles(required) -> any(required, contains(roles, _))
  }
}

fn run_command(collection: Collection(item), command, reply) {
  let watcher = monitor(collection.pid)
  let selector =
    new_selector()
    |> select(reply)
    |> select_specific_monitor(watcher, handle_exit)
  send(collection.inbox, command)
  let result = selector_receive_forever(selector)
  demonitor_process(watcher)
  result
}

fn handle_exit(_down: Down) {
  Error(create_denial("Memory collection unavailable"))
}
