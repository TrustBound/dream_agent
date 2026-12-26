import dream_access.{create_agent_ref}
import dream_agent/agent.{create_binding}
import dream_agent/config.{
  Codec, Definition, add_agent, create_config, serialize_input, validate_config,
}
import dream_agent/embedder.{type Embedding, Embedding, IndexedEmbedding}
import dream_agent/error.{AgentError, agent_error_to_dream_error}
import dream_agent/failure.{
  DuplicateEmbedding, MissingEmbedding, UnexpectedDocuments, UnexpectedEmbedding,
  WrongDimensions,
}
import dream_agent/identity.{DefinitionVersion}
import dream_agent/outcome.{DefinitionUnavailable, EmbeddingFailed, RunChanged}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max}
import gleam/dynamic/decode.{
  float as read_float, list as read_list, map, string as read_text,
}
import gleam/json.{array, float, string}
import gleam/option.{None, Some}
import snippets/embed_documents.{
  adapter, documents, encode_documents, encode_registered, fixture,
}

pub fn tests() -> TestSuite {
  describe("Typed embedding adapters", [
    it("register the offline adapter under the declared typed definition", fn() {
      // Arrange
      let assert Some(mock) = fixture(["doc"], Ok([row(0)]), 2)
      let reference = create_agent_ref(max)
      let binding = create_binding(documents(mock), reference:)
      let version = DefinitionVersion("space")
      let codec =
        Definition(
          version,
          Codec(array(_, string), read_list(read_text)),
          Codec(
            array(_, encode),
            read_list(map(read_list(read_float), Embedding)),
          ),
        )
      let config = create_config() |> add_agent(binding, definition: codec)
      // Act
      let assert Ok(registry) = validate_config(config)
      let request = serialize_input(["doc"], binding, definition: codec)
      let actual = encode_registered(mock, registry, codec, request, Nil)
      // Assert
      actual
      |> should
      |> be_equal(Ok([Embedding([2.0, 3.0])]))
      |> or_fail_with("Expected the typed embedding registration")
    }),
    it("reject another adapter behind the same reference", fn() {
      // Arrange
      let assert Some(mock) = fixture(["doc"], Ok([row(0)]), 2)
      let reference = create_agent_ref(max)
      let binding = create_binding(documents(mock), reference:)
      let version = DefinitionVersion("space")
      let codec =
        Definition(
          version,
          Codec(array(_, string), read_list(read_text)),
          Codec(
            array(_, encode),
            read_list(map(read_list(read_float), Embedding)),
          ),
        )
      let config = create_config() |> add_agent(binding, definition: codec)
      let assert Some(other) = fixture(["doc"], Ok([row(0)]), 3)
      // Act
      let assert Ok(registry) = validate_config(config)
      let request = serialize_input(["doc"], binding, definition: codec)
      let actual = encode_registered(other, registry, codec, request, Nil)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(DefinitionUnavailable)))
      |> or_fail_with("Expected a mismatched adapter to be refused")
    }),
    it(
      "keep duplicate text in separate positions despite reordered output",
      fn() {
        // Arrange
        let assert Some(live) = adapter(call, 2)
        let assert Some(mock) = fixture(["same", "same"], Ok(rows()), 2)
        // Act
        let actual = #(
          encode_documents(live, rows(), ["same", "same"]),
          encode_documents(mock, Nil, ["same", "same"]),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(Ok(vectors()), Ok(vectors())))
        |> or_fail_with("Expected identical ordered vectors for both adapters")
      },
    ),
    it("reject an invalid model shape during construction", fn() {
      // Arrange
      let dimensions = 0
      // Act
      let actual = adapter(call, dimensions)
      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with("Expected a declared vector dimension")
    }),
    it("reject an unknown position", fn() {
      // Arrange
      let assert Some(mock) = fixture(["a"], Ok([row(1)]), 2)
      // Act
      let actual = encode_documents(mock, Nil, ["a"])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(EmbeddingFailed(UnexpectedEmbedding(1)))))
      |> or_fail_with("Expected to reject an unknown position")
    }),
    it("reject a negative position", fn() {
      // Arrange
      let assert Some(mock) = fixture(["a"], Ok([row(-1)]), 2)
      // Act
      let actual = encode_documents(mock, Nil, ["a"])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(EmbeddingFailed(UnexpectedEmbedding(-1)))))
      |> or_fail_with("Expected to reject a negative position")
    }),
    it("reject a repeated position", fn() {
      // Arrange
      let assert Some(mock) = fixture(["a", "a"], Ok([row(0), row(0)]), 2)
      // Act
      let actual = encode_documents(mock, Nil, ["a", "a"])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(EmbeddingFailed(DuplicateEmbedding(0)))))
      |> or_fail_with("Expected to reject a repeated position")
    }),
    it("identify a missing result", fn() {
      // Arrange
      let assert Some(mock) = fixture(["a", "b"], Ok([row(1)]), 2)
      // Act
      let actual = encode_documents(mock, Nil, ["a", "b"])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(EmbeddingFailed(MissingEmbedding(0)))))
      |> or_fail_with("Expected to identify a missing result")
    }),
    it("reject a vector from another space", fn() {
      // Arrange
      let assert Some(mock) =
        fixture(["a"], Ok([IndexedEmbedding(0, Embedding([1.0]))]), 2)
      // Act
      let actual = encode_documents(mock, Nil, ["a"])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(EmbeddingFailed(WrongDimensions(0, 2, 1)))))
      |> or_fail_with("Expected to reject a vector from another space")
    }),
    it("refuse a different input order", fn() {
      // Arrange
      let assert Some(mock) = fixture(["a", "b"], Ok(rows()), 2)
      // Act
      let actual = encode_documents(mock, Nil, ["b", "a"])
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(EmbeddingFailed(UnexpectedDocuments))))
      |> or_fail_with("Expected to refuse a different input order")
    }),

    it("preserve an adapter error without exposing private documents", fn() {
      // Arrange
      let reason = problem(RunChanged)
      let assert Some(mock) = fixture(["private"], Error(reason), 2)
      // Act
      let actual = encode_documents(mock, Nil, ["private"])
      // Assert
      actual
      |> should
      |> be_equal(Error(reason))
      |> or_fail_with("Expected the original typed failure")
    }),
  ])
}

fn call(rows, _documents) {
  Ok(rows)
}

fn vectors() {
  [Embedding([2.0, 3.0]), Embedding([4.0, 5.0])]
}

fn rows() {
  [IndexedEmbedding(1, Embedding([4.0, 5.0])), row(0)]
}

fn row(index) {
  IndexedEmbedding(index, Embedding([2.0, 3.0]))
}

fn problem(reason) {
  agent_error_to_dream_error(AgentError(None, None, reason))
}

fn encode(vector: Embedding) {
  array(vector.values, float)
}
