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
