//// Use a typed embedding adapter or a deterministic offline fixture.
//// Correlate by the original input position, even for repeated text.
//// The caller supplies authorized services and the provider admission gate.

import dream_agent/agent.{type Agent, create_binding, create_workflow_agent}
import dream_agent/config.{
  type Definition, type Registry, type StoredInput, deserialize_input,
}
import dream_agent/error.{type AgentError}
import dream_agent/failure.{
  DuplicateEmbedding, MissingEmbedding, UnexpectedDocuments, UnexpectedEmbedding,
  WrongDimensions,
}
import dream_agent/internal/agent/contract.{create_contract}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/outcome.{EmbeddingFailed}
import dream_errors.{type Error}
import gleam/dict.{get, has_key, insert, new}
import gleam/list.{index_map, length, try_fold, try_map}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

/// A vector in the adapter's declared space.
pub type Embedding {
  /// Keep coordinates in their original order.
  Embedding(values: List(Float))
}

/// Adapter responses may arrive in a different order from the inputs.
pub type IndexedEmbedding {
  /// A zero-based input position and its result.
  IndexedEmbedding(index: Int, vector: Embedding)
}

/// One registered adapter. Do not change its model or space under a pin.
pub opaque type Embedder(services) {
  /// The harness owns provider admission, credentials and accounting.
  Embedder(
    call: fn(services, List(String)) ->
      Result(List(IndexedEmbedding), Error(AgentError)),
    dimensions: Int,
    shape: RequestShape,
  )
}

type RequestShape {
  BatchRequest
  DocumentRequest
}

/// Mark a multi-document adapter whose transport emits one request per input.
@internal
pub fn set_document_requests(
  adapter: Embedder(services),
) -> Embedder(services) {
  Embedder(..adapter, shape: DocumentRequest)
}

/// A provider turn and attempt ID correspond to one wire request.
@internal
pub fn is_single_request(
  adapter: Embedder(services),
  documents: List(String),
) -> Bool {
  case adapter.shape, documents {
    BatchRequest, _ | DocumentRequest, [_] -> True
    DocumentRequest, _ -> False
  }
}

/// Declare the exact dimensionality expected from the selected model.
///
/// ### Register a document embedder <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/embed_documents.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent}
/// import dream_agent/config.{type Definition, type Registry, type StoredInput}
/// import dream_agent/embedder.{
///   type Embedder, type Embedding, type IndexedEmbedding, create_embedder,
///   create_mock_embedder, embedder, run_embedder, run_registered_embedder,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn adapter(
///   call: fn(services, List(String)) ->
///     Result(List(IndexedEmbedding), Error(AgentError)),
///   dimensions: Int,
/// ) -> Option(Embedder(services)) {
///   create_embedder(call, dimensions:)
/// }
///
/// pub fn fixture(
///   input: List(String),
///   response: Result(List(IndexedEmbedding), Error(AgentError)),
///   dimensions: Int,
/// ) -> Option(Embedder(services)) {
///   create_mock_embedder(input, response:, dimensions:)
/// }
///
/// pub fn documents(
///   adapter: Embedder(services),
/// ) -> Agent(services, List(String), List(Embedding)) {
///   embedder(adapter)
/// }
///
/// pub fn encode_documents(
///   adapter: Embedder(services),
///   services: services,
///   documents: List(String),
/// ) -> Result(List(Embedding), Error(AgentError)) {
///   run_embedder(adapter, documents, services:)
/// }
///
/// pub fn encode_registered(
///   adapter: Embedder(services),
///   registry: Registry(services),
///   definition: Definition(List(String), List(Embedding)),
///   input: StoredInput,
///   services: services,
/// ) -> Result(List(Embedding), Error(AgentError)) {
///   run_registered_embedder(adapter, input, registry:, definition:, services:)
/// }
/// ```
pub fn create_embedder(
  call: fn(services, List(String)) ->
    Result(List(IndexedEmbedding), Error(AgentError)),
  dimensions dimensions: Int,
) -> Option(Embedder(services)) {
  case dimensions > 0 {
    True -> Some(Embedder(call, dimensions, BatchRequest))
    False -> None
  }
}

/// Return the scripted response only for the expected ordered inputs.
///
/// ### Register a document embedder <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/embed_documents.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent}
/// import dream_agent/config.{type Definition, type Registry, type StoredInput}
/// import dream_agent/embedder.{
///   type Embedder, type Embedding, type IndexedEmbedding, create_embedder,
///   create_mock_embedder, embedder, run_embedder, run_registered_embedder,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn adapter(
///   call: fn(services, List(String)) ->
///     Result(List(IndexedEmbedding), Error(AgentError)),
///   dimensions: Int,
/// ) -> Option(Embedder(services)) {
///   create_embedder(call, dimensions:)
/// }
///
/// pub fn fixture(
///   input: List(String),
///   response: Result(List(IndexedEmbedding), Error(AgentError)),
///   dimensions: Int,
/// ) -> Option(Embedder(services)) {
///   create_mock_embedder(input, response:, dimensions:)
/// }
///
/// pub fn documents(
///   adapter: Embedder(services),
/// ) -> Agent(services, List(String), List(Embedding)) {
///   embedder(adapter)
/// }
///
/// pub fn encode_documents(
///   adapter: Embedder(services),
///   services: services,
///   documents: List(String),
/// ) -> Result(List(Embedding), Error(AgentError)) {
///   run_embedder(adapter, documents, services:)
/// }
///
/// pub fn encode_registered(
///   adapter: Embedder(services),
///   registry: Registry(services),
///   definition: Definition(List(String), List(Embedding)),
///   input: StoredInput,
///   services: services,
/// ) -> Result(List(Embedding), Error(AgentError)) {
///   run_registered_embedder(adapter, input, registry:, definition:, services:)
/// }
/// ```
pub fn create_mock_embedder(
  expected: List(String),
  response response: Result(List(IndexedEmbedding), Error(AgentError)),
  dimensions dimensions: Int,
) -> Option(Embedder(services)) {
  let call = fn(_services, documents) {
    get_response(expected, documents, response)
  }
  create_embedder(call, dimensions:)
}

/// Bind and register the adapter like any other typed workflow agent.
///
/// ### Register a document embedder <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/embed_documents.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent}
/// import dream_agent/config.{type Definition, type Registry, type StoredInput}
/// import dream_agent/embedder.{
///   type Embedder, type Embedding, type IndexedEmbedding, create_embedder,
///   create_mock_embedder, embedder, run_embedder, run_registered_embedder,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn adapter(
///   call: fn(services, List(String)) ->
///     Result(List(IndexedEmbedding), Error(AgentError)),
///   dimensions: Int,
/// ) -> Option(Embedder(services)) {
///   create_embedder(call, dimensions:)
/// }
///
/// pub fn fixture(
///   input: List(String),
///   response: Result(List(IndexedEmbedding), Error(AgentError)),
///   dimensions: Int,
/// ) -> Option(Embedder(services)) {
///   create_mock_embedder(input, response:, dimensions:)
/// }
///
/// pub fn documents(
///   adapter: Embedder(services),
/// ) -> Agent(services, List(String), List(Embedding)) {
///   embedder(adapter)
/// }
///
/// pub fn encode_documents(
///   adapter: Embedder(services),
///   services: services,
///   documents: List(String),
/// ) -> Result(List(Embedding), Error(AgentError)) {
///   run_embedder(adapter, documents, services:)
/// }
///
/// pub fn encode_registered(
///   adapter: Embedder(services),
///   registry: Registry(services),
///   definition: Definition(List(String), List(Embedding)),
///   input: StoredInput,
///   services: services,
/// ) -> Result(List(Embedding), Error(AgentError)) {
///   run_registered_embedder(adapter, input, registry:, definition:, services:)
/// }
/// ```
pub fn embedder(
  adapter: Embedder(services),
) -> Agent(services, List(String), List(Embedding)) {
  create_workflow_agent("embedder", create_contract(adapter, Nil))
}

/// Validate the entire response before returning vectors in input order.
///
/// ### Register a document embedder <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/embed_documents.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent}
/// import dream_agent/config.{type Definition, type Registry, type StoredInput}
/// import dream_agent/embedder.{
///   type Embedder, type Embedding, type IndexedEmbedding, create_embedder,
///   create_mock_embedder, embedder, run_embedder, run_registered_embedder,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn adapter(
///   call: fn(services, List(String)) ->
///     Result(List(IndexedEmbedding), Error(AgentError)),
///   dimensions: Int,
/// ) -> Option(Embedder(services)) {
///   create_embedder(call, dimensions:)
/// }
///
/// pub fn fixture(
///   input: List(String),
///   response: Result(List(IndexedEmbedding), Error(AgentError)),
///   dimensions: Int,
/// ) -> Option(Embedder(services)) {
///   create_mock_embedder(input, response:, dimensions:)
/// }
///
/// pub fn documents(
///   adapter: Embedder(services),
/// ) -> Agent(services, List(String), List(Embedding)) {
///   embedder(adapter)
/// }
///
/// pub fn encode_documents(
///   adapter: Embedder(services),
///   services: services,
///   documents: List(String),
/// ) -> Result(List(Embedding), Error(AgentError)) {
///   run_embedder(adapter, documents, services:)
/// }
///
/// pub fn encode_registered(
///   adapter: Embedder(services),
///   registry: Registry(services),
///   definition: Definition(List(String), List(Embedding)),
///   input: StoredInput,
///   services: services,
/// ) -> Result(List(Embedding), Error(AgentError)) {
///   run_registered_embedder(adapter, input, registry:, definition:, services:)
/// }
/// ```
pub fn run_embedder(
  adapter: Embedder(services),
  documents: List(String),
  services services: services,
) -> Result(List(Embedding), Error(AgentError)) {
  use rows <- try(adapter.call(services, documents))
  let count = length(documents)
  use index <- try(
    try_fold(rows, new(), fn(results, row) {
      add_vector(results, row, count, adapter.dimensions)
    }),
  )
  let positions = index_map(documents, get_position)
  try_map(positions, find_vector(index, _))
}

/// Require the original registered adapter and codecs before calling it.
/// Authorize the input and provider operation separately before admission.
///
/// ### Register a document embedder <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/embed_documents.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent}
/// import dream_agent/config.{type Definition, type Registry, type StoredInput}
/// import dream_agent/embedder.{
///   type Embedder, type Embedding, type IndexedEmbedding, create_embedder,
///   create_mock_embedder, embedder, run_embedder, run_registered_embedder,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn adapter(
///   call: fn(services, List(String)) ->
///     Result(List(IndexedEmbedding), Error(AgentError)),
///   dimensions: Int,
/// ) -> Option(Embedder(services)) {
///   create_embedder(call, dimensions:)
/// }
///
/// pub fn fixture(
///   input: List(String),
///   response: Result(List(IndexedEmbedding), Error(AgentError)),
///   dimensions: Int,
/// ) -> Option(Embedder(services)) {
///   create_mock_embedder(input, response:, dimensions:)
/// }
///
/// pub fn documents(
///   adapter: Embedder(services),
/// ) -> Agent(services, List(String), List(Embedding)) {
///   embedder(adapter)
/// }
///
/// pub fn encode_documents(
///   adapter: Embedder(services),
///   services: services,
///   documents: List(String),
/// ) -> Result(List(Embedding), Error(AgentError)) {
///   run_embedder(adapter, documents, services:)
/// }
///
/// pub fn encode_registered(
///   adapter: Embedder(services),
///   registry: Registry(services),
///   definition: Definition(List(String), List(Embedding)),
///   input: StoredInput,
///   services: services,
/// ) -> Result(List(Embedding), Error(AgentError)) {
///   run_registered_embedder(adapter, input, registry:, definition:, services:)
/// }
/// ```
pub fn run_registered_embedder(
  adapter: Embedder(services),
  input: StoredInput,
  registry registry: Registry(services),
  definition definition: Definition(List(String), List(Embedding)),
  services services: services,
) -> Result(List(Embedding), Error(AgentError)) {
  let binding = create_binding(embedder(adapter), reference: input.pin.agent)
  use documents <- try(deserialize_input(
    input,
    registry,
    of: binding,
    definition:,
  ))
  run_embedder(adapter, documents, services:)
}

fn get_position(_document, position) {
  position
}

fn get_response(expected, documents, response) {
  case expected == documents {
    True -> response
    False -> Error(create_error(EmbeddingFailed(UnexpectedDocuments)))
  }
}

fn add_vector(results, row: IndexedEmbedding, count, dimensions) {
  let position = row.index
  use Nil <- try(check_position(
    position,
    position >= 0 && position < count,
    has_key(results, position),
  ))
  insert_vector(results, row, dimensions)
}

fn insert_vector(results, row: IndexedEmbedding, dimensions) {
  let position = row.index
  let actual = length(row.vector.values)
  case actual == dimensions {
    True -> Ok(insert(results, position, row.vector))
    False ->
      Error(
        create_error(
          EmbeddingFailed(WrongDimensions(position, dimensions, actual)),
        ),
      )
  }
}

fn check_position(position, valid, duplicate) {
  case valid, duplicate {
    False, _ ->
      Error(create_error(EmbeddingFailed(UnexpectedEmbedding(position))))
    _, True ->
      Error(create_error(EmbeddingFailed(DuplicateEmbedding(position))))
    True, False -> Ok(Nil)
  }
}

fn find_vector(index, position) {
  case get(index, position) {
    Ok(vector) -> Ok(vector)
    Error(Nil) ->
      Error(create_error(EmbeddingFailed(MissingEmbedding(position))))
  }
}
