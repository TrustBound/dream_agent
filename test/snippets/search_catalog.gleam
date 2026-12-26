import dream_access.{type AudienceAccess}
import dream_agent/access.{type ToolBinding, type ToolRef}
import dream_agent/error.{type AgentError}
import dream_agent/memory.{type Store, Search}
import dream_agent/tool.{type Tool, type ToolCall}
import dream_agent/tool_search.{
  type Catalog, Catalog, create_search_tool, find_matches,
}
import dream_errors.{type Error}

pub fn catalog(
  store: Store(services, ToolRef),
  offered: List(ToolBinding(services)),
) -> Catalog(services) {
  Catalog(store, offered)
}

pub fn discovery(
  load: fn(ToolCall, services) ->
    Result(#(Catalog(services), AudienceAccess), Error(AgentError)),
) -> Tool(services) {
  create_search_tool(load)
}

pub fn matches(
  index: Catalog(services),
  query: String,
  readers: AudienceAccess,
) -> Result(List(ToolBinding(services)), Error(AgentError)) {
  find_matches(index, Search(query), for: readers)
}
