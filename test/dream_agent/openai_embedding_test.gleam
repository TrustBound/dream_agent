import dream_agent/embedder.{Embedding, run_embedder}
import dream_agent/error.{AgentError, agent_error_to_dream_error}
import dream_agent/failure.{MissingEmbedding, Overloaded, ResponseUnreadable}
import dream_agent/openai.{
  EmbeddingService, NativeDimensions, create_openai_embedding,
}
import dream_agent/outcome.{EmbeddingFailed, ProviderFailed}
import dream_agent/usage.{Usage}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/option.{None, Some}
import snippets/openai_vectors.{vectors}

const batch =
  "{\"data\":[{\"index\":1,\"embedding\":[0,1.0]},{\"index\":0,\"embedding\":[1.0,0]}],\"model\":\"text-embedding-3-small\",\"object\":\"list\",\"usage\":{\"prompt_tokens\":3,\"total_tokens\":3}}"

pub fn tests() -> TestSuite {
  describe("OpenAI embeddings", [
    it("send the configured request and correlate the response", fn() {
      // Arrange
      let requests = new_subject()
      let charges = new_subject()
      let service =
        EmbeddingService(
          fn(path, body) {
            send(requests, #(path, body))
            Ok(batch)
          },
          fn(model, usage) {
            send(charges, #(model, usage))
            Ok(Nil)
          },
        )
      let assert Some(adapter) = vectors(2)
      // Act
      let actual = run_embedder(adapter, ["first", "second"], services: service)
      // Assert
      #(actual, receive_forever(requests), receive_forever(charges))
      |> should
      |> be_equal(#(
        Ok([Embedding([1.0, 0.0]), Embedding([0.0, 1.0])]),
        #(
          "/v1/embeddings",
          "{\"dimensions\":2,\"model\":\"text-embedding-3-small\",\"input\":[\"first\",\"second\"],\"encoding_format\":\"float\"}",
        ),
        #("text-embedding-3-small", Usage(3, 0, 0, 0, 1, 0)),
      ))
      |> or_fail_with("Expected ordered vectors and complete usage")
    }),
    it("account for the response even when a vector is missing", fn() {
      // Arrange
      let events = new_subject()
      let assert Some(adapter) =
        create_openai_embedding("native", dimensions: NativeDimensions(2))
      let service =
        EmbeddingService(
          fn(_, body) {
            send(events, body)
            Ok(
              "{\"data\":[],\"usage\":{\"prompt_tokens\":1,\"total_tokens\":1}}",
            )
          },
          fn(_, usage) {
            send(events, usage_label(usage))
            Ok(Nil)
          },
        )
      // Act
      let actual = run_embedder(adapter, ["text"], services: service)
      // Assert
      #(actual, receive_forever(events), receive_forever(events))
      |> should
      |> be_equal(#(
        failure(EmbeddingFailed(MissingEmbedding(0))),
        "{\"model\":\"native\",\"input\":[\"text\"],\"encoding_format\":\"float\"}",
        "accounted",
      ))
      |> or_fail_with("Expected a billed incomplete response and native width")
    }),
    it("preserve the transport failure", fn() {
      // Arrange
      let assert Some(adapter) = vectors(2)
      let service = EmbeddingService(fn(_, _) { Error(Overloaded) }, record)
      // Act
      let result = run_embedder(adapter, ["text"], services: service)
      // Assert
      result
      |> should
      |> be_equal(failure(ProviderFailed("openai", Overloaded)))
      |> or_fail_with("Expected a typed provider failure")
    }),
    it("reject inconsistent usage", fn() {
      // Arrange
      let body =
        "{\"usage\":{\"prompt_tokens\":1,\"total_tokens\":2},\"data\":[]}"
      // Act
      let result = read(body)
      // Assert
      result
      |> should
      |> be_equal(invalid())
      |> or_fail_with("Expected an invalid usage response")
    }),
    it("reject private data with a safe error", fn() {
      // Arrange
      let body =
        "{\"usage\":{\"prompt_tokens\":1,\"total_tokens\":1},\"data\":\"private\"}"
      // Act
      let result = read(body)
      // Assert
      result
      |> should
      |> be_equal(invalid())
      |> or_fail_with("Expected a safe decoding error")
    }),
  ])
}

fn usage_label(usage) {
  let assert Usage(1, 0, 0, 0, 1, 0) = usage
  "accounted"
}

fn record(_, _) {
  Ok(Nil)
}

fn read(body) {
  let assert Some(adapter) = vectors(2)
  run_embedder(
    adapter,
    ["text"],
    services: EmbeddingService(fn(_, _) { Ok(body) }, record),
  )
}

fn failure(reason) {
  Error(agent_error_to_dream_error(AgentError(None, None, reason)))
}

fn invalid() {
  failure(ProviderFailed(
    "openai",
    ResponseUnreadable("Invalid OpenAI embedding response"),
  ))
}
