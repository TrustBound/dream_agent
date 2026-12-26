# Memory and retrieval

A maintenance assistant can answer questions from a shared handbook while keeping each technician's notes private. Trace one handbook revision from ingestion to a model request. The same steps work without a model when an application only needs search results.

[Storage](#storage) · [Passages](#passages) · [Vectors](#vectors) · [Search](#search) · [Recall](#recall) · [Publication](#publication)

<a id="storage"></a>

## Keep personal notes separate

Bind the store to the authenticated writer. Give each note an origin that identifies the source revision. The collection below stores strings and restricts new notes to their owner. Keep handbook passages in a different collection whose audience the application resolves. Never derive the audience from the handbook text.

Call `round_trip` to check the codec before writing. Call `record` with the original source to save the item. A successful codec check says nothing about write permission.

### Declare an owner-scoped memory <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/typed_memory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/error.{type AgentError}
import dream_agent/history.{type Origin}
import dream_agent/memory.{
  type Memory, type Store, item_to_text, memory, owner_audience, parse_item,
  save_item, serialize_item, set_audience, set_store,
}
import dream_agent/schema.{string_schema}
import dream_errors.{type Error}
import gleam/function.{identity}
import gleam/json.{string}

pub fn notes(store: Store(services, String)) -> Memory(services, String) {
  memory(
    name: "notes",
    schema: string_schema(),
    to_json: string,
    describe: identity,
  )
  |> set_store(store)
  |> set_audience(owner_audience)
}

pub fn round_trip(
  definition: Memory(services, String),
  note: String,
) -> Result(String, Error(AgentError)) {
  let encoded = serialize_item(definition, note)
  parse_item(definition, encoded)
}

pub fn record(
  definition: Memory(services, String),
  note: String,
  source: Origin,
) -> Result(Nil, Error(AgentError)) {
  save_item(definition, note, origin: source)
}

pub fn preview(definition: Memory(services, String), note: String) -> String {
  item_to_text(definition, note)
}
```

<a id="passages"></a>

## Split a handbook with ordinary code

For a section headed `# Pump maintenance`, keep its source and byte offset so a result can link to the exact revision. The named function below splits on headings. Register the function and the save stage with their definitions to make the same steps available after a restart. No language model decides where the section begins.

### Preserve source positions through ingestion <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/outline.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AgentRef}
import dream_agent/agent.{type Agent, agent}
import dream_agent/application.{apply, create_application}
import dream_agent/config.{type Definition}
import dream_agent/memory_stage.{type Line, add_memory_stage}
import dream_agent/passage.{type Markdown, type Passage, split_markdown}
import gleam/list.{map}
import gleam/option.{type Option, map as map_option}
import gleam/string.{join, starts_with}

pub fn by_title(document: Markdown) -> List(Passage) {
  split_markdown(document, before: title)
}

pub fn outline(
  definition: Definition(Markdown, List(Passage)),
  reference: AgentRef,
  save: Line(services, List(Passage), List(Passage)),
) -> Option(Agent(services, Markdown, List(Passage))) {
  use operation <- map_option(create_application(
    by_title,
    definition:,
    describe: preview,
  ))
  agent(name: "outline")
  |> apply(with: operation, reference:)
  |> add_memory_stage(save)
}

fn title(line: String) -> Bool {
  starts_with(line, "# ")
}

fn preview(passages: List(Passage)) -> String {
  join(map(passages, body), "")
}

fn body(passage: Passage) -> String {
  passage.text
}
```

<a id="vectors"></a>

## Index passages

Send only text cleared for the embedding provider. Use the dimensions of the selected model and bind each returned vector to its matching passage by input position. Keep its embedding space, source chain and audience with the indexed record. A model change requires a compatible space before vectors can be compared.

Use `fixture` with indexed responses to check ordering offline. For a real adapter, `encode_documents` calls the provider directly. Use `encode_registered` when the stored input needs the registered definition.

### Register a document embedder <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/embed_documents.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/agent.{type Agent}
import dream_agent/config.{type Definition, type Registry, type StoredInput}
import dream_agent/embedder.{
  type Embedder, type Embedding, type IndexedEmbedding, create_embedder,
  create_mock_embedder, embedder, run_embedder, run_registered_embedder,
}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn adapter(
  call: fn(services, List(String)) ->
    Result(List(IndexedEmbedding), Error(AgentError)),
  dimensions: Int,
) -> Option(Embedder(services)) {
  create_embedder(call, dimensions:)
}

pub fn fixture(
  input: List(String),
  response: Result(List(IndexedEmbedding), Error(AgentError)),
  dimensions: Int,
) -> Option(Embedder(services)) {
  create_mock_embedder(input, response:, dimensions:)
}

pub fn documents(
  adapter: Embedder(services),
) -> Agent(services, List(String), List(Embedding)) {
  embedder(adapter)
}

pub fn encode_documents(
  adapter: Embedder(services),
  services: services,
  documents: List(String),
) -> Result(List(Embedding), Error(AgentError)) {
  run_embedder(adapter, documents, services:)
}

pub fn encode_registered(
  adapter: Embedder(services),
  registry: Registry(services),
  definition: Definition(List(String), List(Embedding)),
  input: StoredInput,
  services: services,
) -> Result(List(Embedding), Error(AgentError)) {
  run_registered_embedder(adapter, input, registry:, definition:, services:)
}
```

<a id="search"></a>

## Search for everyone in the room

When two technicians share a session, supply both current readers. A handbook section may qualify through different roles for each technician. A private note visible only to the first technician must stay out of the ranked results, even if its vector is the closest match.

The PostgreSQL adapter uses the host connection. Check availability before serving a vector query. Use the authorized source references and current reader projection in the same query before ranking. Keep the origin from each match when building citations. See [Getting started](getting-started.html) for the SQL bindings and extension check.

### Read PostgreSQL memory <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/postgres_notes.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AudienceAccess}
import dream_agent/error.{type AgentError}
import dream_agent/memory.{Search}
import dream_agent/store/postgres.{
  type Availability, type Connection, type Match, create_postgres_store,
  load_matches,
}
import dream_errors.{type Error}

pub fn initialize(
  connection: Connection(services, item),
) -> Result(Availability(services, item), Error(AgentError)) {
  create_postgres_store(connection)
}

pub fn inspect_matches(
  query: String,
  readers: AudienceAccess,
  connection: Connection(services, item),
) -> Result(List(Match(item)), Error(AgentError)) {
  load_matches(Search(query), connection, for: readers)
}
```

<a id="recall"></a>

## Prepare a model turn

Pass the current readers again at recall. Keep the returned origins with the turn. If a technician loses access or the handbook revision is removed, rebuild affected context from permitted sources before sending another request. Recheck any summary or provider state that depended on the removed revision.

### Recall authorized notes <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recall_notes.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_access.{type AudienceAccess}
import dream_agent/agent.{type Agent}
import dream_agent/error.{type AgentError}
import dream_agent/history.{type Origin}
import dream_agent/memory.{type Memory, Search}
import dream_agent/turn.{type State, load_recalled_state, recall}
import dream_errors.{type Error}

pub fn recall_notes(
  agent: Agent(services, String, output),
  notes: Memory(services, item),
  readers: AudienceAccess,
  question: String,
  reference: String,
) -> Result(#(State(services, output), List(Origin)), Error(AgentError)) {
  agent
  |> recall(notes)
  |> load_recalled_state(
    input: question,
    reference: reference,
    search: Search(question),
    for: readers,
  )
}
```

<a id="publication"></a>

## Keep publication separate

Finding a passage that says “replace the pump” supplies evidence for an answer. It does not install a new procedure. Require the application’s publication policy to approve the exact stored version and record the verdict with its sources. A denial leaves the ordinary note intact. Editing a published version requires a new decision. Check access and source availability again before loading approved instructions.

### Authorize a specific version <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/publish_version.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/authorization.{type ManagedResult}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type DecisionId}
import dream_agent/procedure.{
  type Publisher, type Version, save_publication_decision,
}
import dream_errors.{type Error}

pub fn publish_version(
  version: Version,
  decision: DecisionId,
  publisher: Publisher,
) -> Result(ManagedResult(DecisionId), Error(AgentError)) {
  save_publication_decision(version, decision:, using: publisher)
}
```
