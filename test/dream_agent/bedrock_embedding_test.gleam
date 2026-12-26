import dream_agent/bedrock.{EmbeddingService, create_credentials}
import dream_agent/embedder.{Embedding, run_embedder}
import dream_agent/error.{AgentError, agent_error_to_dream_error}
import dream_agent/failure.{CredentialsRejected, Overloaded, ResponseUnreadable}
import dream_agent/outcome.{ProviderFailed}
import dream_agent/usage.{Usage}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/bit_array.{from_string}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/list.{key_find}
import gleam/option.{None, Some}
import gleam/time/timestamp.{parse_rfc3339}
import snippets/titan_vectors.{vectors}

const model = "amazon.titan-embed-text-v2:0"

pub fn tests() -> TestSuite {
  describe("Titan embeddings", [
    it("keep an earlier charge when admission refuses the next document", fn() {
      // Arrange
      let charges = new_subject()
      let runtime = service(accepted)
      let limited =
        EmbeddingService(..runtime, admit: fn(_, index) {
          admit_first(index, charges)
        })
      let assert Some(adapter) = vectors(2, False)
      // Act
      let actual = run_embedder(adapter, ["first", "second"], services: limited)
      // Assert
      #(actual, receive_forever(charges))
      |> should
      |> be_equal(#(failure(Overloaded), Usage(2, 0, 0, 0, 1, 0)))
      |> or_fail_with("Expected the original charge without a partial result")
    }),
    it("sign each input and save each usage receipt", fn() {
      // Arrange
      let requests = new_subject()
      let charges = new_subject()
      let runtime =
        service(fn(record, headers, body) {
          let assert Ok(_) = key_find(headers, "authorization")
          send(requests, #(record.path, body))
          Ok(from_string("{\"inputTextTokenCount\":2,\"embedding\":[0,1.0]}"))
        })
      let admitted =
        EmbeddingService(..runtime, admit: fn(name, index) {
          Ok(fn(usage) {
            send(charges, #(name, index, usage))
            Ok(Nil)
          })
        })
      let assert Some(adapter) = vectors(2, True)
      let path = "/model/amazon.titan-embed-text-v2%3A0/invoke"
      let wire =
        from_string(
          "{\"inputText\":\"hello\",\"dimensions\":2,\"normalize\":true}",
        )
      let usage = Usage(2, 0, 0, 0, 1, 0)
      // Act
      let actual = run_embedder(adapter, ["hello", "hello"], services: admitted)
      // Assert
      #(
        actual,
        receive_forever(requests),
        receive_forever(requests),
        receive_forever(charges),
        receive_forever(charges),
      )
      |> should
      |> be_equal(#(
        Ok([Embedding([0.0, 1.0]), Embedding([0.0, 1.0])]),
        #(path, wire),
        #(path, wire),
        #(model, 0, usage),
        #(model, 1, usage),
      ))
      |> or_fail_with("Expected two independently signed and charged requests")
    }),
    it("keep typed transport failure", fn() {
      // Arrange
      let runtime = service(fn(_, _, _) { Error(Overloaded) })
      // Act
      let result = read(runtime)
      // Assert
      result
      |> should
      |> be_equal(failure(Overloaded))
      |> or_fail_with("Expected safe transport failure")
    }),
    it("refuse missing credentials before transport", fn() {
      // Arrange
      let runtime = service(fn(_, _, _) { panic as "unsigned request" })
      // Act
      let result = read(EmbeddingService(..runtime, credentials: fn() { None }))
      // Assert
      result
      |> should
      |> be_equal(failure(CredentialsRejected))
      |> or_fail_with("Expected credential rejection")
    }),
    it("refuse impossible usage", fn() {
      // Arrange
      let runtime =
        service(fn(_, _, _) {
          Ok(from_string("{\"inputTextTokenCount\":-1,\"embedding\":[0,1]}"))
        })
      // Act
      let result = read(runtime)
      // Assert
      result
      |> should
      |> be_equal(invalid())
      |> or_fail_with("Expected invalid usage")
    }),
    it("hide malformed content", fn() {
      // Arrange
      let runtime =
        service(fn(_, _, _) {
          Ok(from_string(
            "{\"inputTextTokenCount\":3,\"embedding\":\"private\"}",
          ))
        })
      // Act
      let result = read(runtime)
      // Assert
      result
      |> should
      |> be_equal(invalid())
      |> or_fail_with("Expected a safe error")
    }),
  ])
}

fn service(transport) {
  let assert Ok(time) = parse_rfc3339("2025-02-03T04:05:06.567Z")
  EmbeddingService(
    "bedrock-runtime.us-east-1.amazonaws.com",
    "us-east-1",
    fn() { time },
    fn() {
      Some(create_credentials(
        access_key_id: "EXAMPLEACCESS",
        secret_access_key: "example-secret-never-real",
      ))
    },
    admit,
    transport,
  )
}

fn admit(_, _) {
  Ok(record)
}

fn record(_) {
  Ok(Nil)
}

fn read(runtime) {
  let assert Some(adapter) = vectors(2, False)
  run_embedder(adapter, ["text"], services: runtime)
}

fn failure(reason) {
  Error(
    agent_error_to_dream_error(AgentError(
      None,
      None,
      ProviderFailed("bedrock", reason),
    )),
  )
}

fn invalid() {
  failure(ResponseUnreadable("Invalid Titan embedding response"))
}

fn admit_first(index, charges) {
  case index {
    0 -> Ok(fn(usage) { save_first(charges, usage) })
    _ -> failure(Overloaded)
  }
}

fn save_first(charges, usage) {
  send(charges, usage)
  Ok(Nil)
}

fn accepted(_, _, body) {
  let assert True =
    body
    == from_string(
      "{\"inputText\":\"first\",\"dimensions\":2,\"normalize\":false}",
    )
  Ok(from_string("{\"inputTextTokenCount\":2,\"embedding\":[1,0]}"))
}
