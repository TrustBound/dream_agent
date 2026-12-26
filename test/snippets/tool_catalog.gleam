import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RpcId}
import dream_agent/mcp.{
  type CatalogContinuation, type CatalogQuery, type CatalogRequest,
  type ToolCatalog, type ToolRevision, is_catalog_fresh, start_next_catalog,
  start_tool_catalog,
}
import dream_errors.{type Error}
import gleam/erlang/reference.{type Reference}
import gleam/time/duration.{type Duration}

pub fn request_catalog(
  revision: ToolRevision,
  id: RpcId,
  query: CatalogQuery,
) -> CatalogRequest {
  start_tool_catalog(revision, id, query)
}

pub fn check_freshness(
  catalog: ToolCatalog,
  current: ToolRevision,
  query: CatalogQuery,
  age: Duration,
) -> Bool {
  is_catalog_fresh(catalog, current, query, elapsed: age)
}

pub fn next_page(
  continuation: CatalogContinuation,
  id: RpcId,
  audience: Reference,
) -> Result(CatalogRequest, Error(AgentError)) {
  start_next_catalog(continuation, id, audience:)
}
