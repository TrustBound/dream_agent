//// Bind the optional SQL in priv/memory to an application's PostgreSQL
//// transaction. Keep provider accounting in the harness's query planner.

import dream_access.{type AudienceAccess}
import dream_agent/access.{
  type ReaderColumns, NoRows, RequireAll, audience_to_predicate,
}
import dream_agent/embedder.{type Embedding}
import dream_agent/error.{type AgentError}
import dream_agent/history.{
  type Origin, type Sourced, create_denial, require_organization,
}
import dream_agent/memory.{type Audience, type Search, type Store, Store}
import dream_agent/tool.{type Tool}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}
import gleam/list.{map}
import gleam/option.{type Option}
import gleam/result.{try}

/// The application selects the text configuration or distance explicitly.
pub type Ranking {
  /// Use PostgreSQL's named text search configuration.
  Text(configuration: String)
  /// Compare directions.
  Cosine(embedding: Embedding)
  /// Compare Euclidean distances.
  Euclidean(embedding: Embedding)
  /// Maximize the inner product.
  InnerProduct(embedding: Embedding)
}

/// The harness supplies an authorized set of references and vector space.
pub type Plan {
  /// Bind all fields as parameters in the same search statement.
  Plan(collection: Uuid, permitted: List(Uuid), space: Uuid, ranking: Ranking)
}

/// Complete input to the parameterized search in priv/memory/search.sql.
pub type Query {
  /// Each projected reader must qualify, including the accountable reader.
  Query(search: Search, readers: List(ReaderColumns), plan: Plan)
}

/// The driver decodes only rows selected by the shared database predicate.
pub type Match(item) {
  /// Retain the original identity and audience for authorized inspection.
  Match(item: Sourced(item), audience: Audience, owner: Option(String))
}

/// Bind callbacks to a trusted transaction and collection. The write and
/// removal paths enforce current policy within their own mutations.
pub type Connection(services, item) {
  /// Probe the extension before executing the optional installation script.
  Connection(
    available: fn() -> Result(Bool, Error(AgentError)),
    install: fn() -> Result(Nil, Error(AgentError)),
    plan: fn(Search, AudienceAccess) -> Result(Plan, Error(AgentError)),
    query: fn(Query) -> Result(List(Match(item)), Error(AgentError)),
    save: fn(item, Audience, Origin) -> Result(Nil, Error(AgentError)),
    forget: fn(Query) -> Result(Int, Error(AgentError)),
    tools: fn() -> List(Tool(services)),
  )
}

/// An unavailable capability is distinct from a failed database transaction.
pub type Availability(services, item) {
  /// Report "pgvector is not installed" when this collection is required.
  MissingVector
  /// The configured collection is ready to serve typed storage operations.
  Available(Store(services, item))
}

/// Initialize only when this collection is used. Supply a migration owner for
/// installation and a tenant-scoped runtime role for ordinary operations.
///
/// ### Read PostgreSQL memory <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/postgres_notes.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/memory.{Search}
/// import dream_agent/store/postgres.{
///   type Availability, type Connection, type Match, create_postgres_store,
///   load_matches,
/// }
/// import dream_errors.{type Error}
///
/// pub fn initialize(
///   connection: Connection(services, item),
/// ) -> Result(Availability(services, item), Error(AgentError)) {
///   create_postgres_store(connection)
/// }
///
/// pub fn inspect_matches(
///   query: String,
///   readers: AudienceAccess,
///   connection: Connection(services, item),
/// ) -> Result(List(Match(item)), Error(AgentError)) {
///   load_matches(Search(query), connection, for: readers)
/// }
/// ```
pub fn create_postgres_store(
  connection: Connection(services, item),
) -> Result(Availability(services, item), Error(AgentError)) {
  use present <- try(connection.available())
  case present {
    False -> Ok(MissingVector)
    True -> {
      use Nil <- try(connection.install())
      Ok(
        Available(Store(
          fn(search, readers) { find_items(search, readers, connection) },
          connection.save,
          fn(search, readers) { remove_items(search, readers, connection) },
          connection.tools,
        )),
      )
    }
  }
}

/// Inspect the source, original audience and owner in the same authorized read.
///
/// ### Read PostgreSQL memory <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/postgres_notes.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/memory.{Search}
/// import dream_agent/store/postgres.{
///   type Availability, type Connection, type Match, create_postgres_store,
///   load_matches,
/// }
/// import dream_errors.{type Error}
///
/// pub fn initialize(
///   connection: Connection(services, item),
/// ) -> Result(Availability(services, item), Error(AgentError)) {
///   create_postgres_store(connection)
/// }
///
/// pub fn inspect_matches(
///   query: String,
///   readers: AudienceAccess,
///   connection: Connection(services, item),
/// ) -> Result(List(Match(item)), Error(AgentError)) {
///   load_matches(Search(query), connection, for: readers)
/// }
/// ```
pub fn load_matches(
  search: Search,
  connection: Connection(services, item),
  for readers: AudienceAccess,
) -> Result(List(Match(item)), Error(AgentError)) {
  use query <- try(build_query(search, readers, connection))
  connection.query(query)
}

fn find_items(search, readers, connection: Connection(services, item)) {
  use matches <- try(load_matches(search, connection, for: readers))
  Ok(map(matches, get_item))
}

fn get_item(row: Match(item)) {
  row.item
}

fn remove_items(search, readers, connection: Connection(services, item)) {
  use query <- try(build_query(search, readers, connection))
  connection.forget(query)
}

fn build_query(search, readers, connection: Connection(services, item)) {
  case audience_to_predicate(readers) {
    NoRows(reason) -> Error(create_denial(reason))
    RequireAll(first, rest) -> {
      use _ <- try(require_organization(readers))
      use plan <- try(connection.plan(search, readers))
      Ok(Query(search, [first, ..rest], plan))
    }
  }
}
