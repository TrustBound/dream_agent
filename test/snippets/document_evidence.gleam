import dream_agent/error.{type AgentError}
import dream_agent/history.{type Source, Original}
import dream_agent/message.{ResultText}
import dream_agent/passage.{type Passage, Passage}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolFailure, type ToolOutput, Rejected,
  Returned, ToolOutput, run_tool,
}
import dream_errors.{type Error}
import gleam/bool.{guard}
import gleam/float.{compare}
import gleam/json.{string, to_string}
import gleam/list.{contains, filter, flatten, map, sort}
import gleam/result.{map_error, try}

// This external index uses two coordinates for the worked example.
pub type Document {
  Document(source: Source, heading: String, vector: #(Float, Float))
}

pub type Link {
  Link(source: Source, related: Source, record: Source, relation: String)
}

pub type RetrievalFailure {
  NoPermittedPath
  InvalidLookup(Error(AgentError))
  Declined(ToolFailure)
  UnexpectedReply(ToolOutput)
}

// The harness supplies the current permitted originals and an authorized
// read-only lookup bound to this contract and its immutable source.
pub fn load_evidence(
  question: #(Float, Float),
  documents: List(Document),
  graph: List(Link),
  permitted: List(Source),
  contract: Source,
  key: String,
  lookup: Tool(services),
  call: ToolCall,
  services: services,
) -> Result(List(Passage), RetrievalFailure) {
  let ranked =
    documents
    |> filter(fn(document) { contains(permitted, document.source) })
    |> sort(fn(a, b) { compare(score(question, b), score(question, a)) })
  use related <- try(find_links(ranked, graph, permitted, contract))
  use reply <- try(
    run_tool(lookup, call, services, arguments: to_string(string(key)))
    |> map_error(InvalidLookup),
  )
  use body <- try(require_text(reply))
  let hits =
    map(ranked, fn(document) {
      Passage(Original(document.source), 0, document.heading)
    })
  Ok(flatten([hits, related, [Passage(Original(contract), 0, body)]]))
}

fn find_links(ranked: List(Document), graph: List(Link), permitted, contract) {
  case ranked, contains(permitted, contract) {
    [first, ..], True -> require_links(graph, first.source, contract, permitted)
    _, _ -> Error(NoPermittedPath)
  }
}

fn require_links(graph: List(Link), policy, contract, permitted) {
  let related =
    graph
    |> filter(fn(edge) { is_permitted(edge, policy, contract, permitted) })
    |> map(fn(edge) { Passage(Original(edge.record), 0, edge.relation) })
  use <- guard(related == [], Error(NoPermittedPath))
  Ok(related)
}

fn is_permitted(edge: Link, policy, contract, permitted) -> Bool {
  case edge.source == policy, edge.related == contract {
    True, True -> contains(permitted, edge.record)
    _, _ -> False
  }
}

fn require_text(reply) {
  case reply {
    Returned(ToolOutput([ResultText(body)])) -> Ok(body)
    Rejected(reason) -> Error(Declined(reason))
    Returned(other) -> Error(UnexpectedReply(other))
  }
}

fn score(query: #(Float, Float), document: Document) -> Float {
  query.0 *. document.vector.0 +. query.1 *. document.vector.1
}
