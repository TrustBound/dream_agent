//// Drive the adapter boundary without sending network traffic.

import dream_agent/error.{AgentError}
import dream_agent/failure.{
  type ProviderFailure, ConnectionFailed, CredentialsRejected, Overloaded,
  ProviderMismatch, RateLimited, StateMismatch, StreamBroken,
}
import dream_agent/message.{AssistantText, ToolUse, UserMessage, UserText}
import dream_agent/outcome.{ProviderFailed}
import dream_agent/provider.{
  type Capabilities, type ModelEvent, type ModelRequest, type ModelResponse,
  type Provider, type ProviderSettings, Capabilities, CurrentInstructions,
  MediumEffort, Model, ModelOptions, ModelReceipt, ModelRequest, ModelResponse,
  NoCache, ProviderState, RateCounter, RateObservation, ServerContext,
  StableInstructions, TextDelta, ToolDefinition, ToolUseRequested,
  add_secret_header, create_settings, get_base_url, get_capabilities,
  get_secret_headers, provider, run_request,
}
import dream_agent/usage.{Usage}
import dream_errors.{Failed, Invalid, Unavailable}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/json.{object}
import gleam/option.{None, Some}
import gleam/result.{try}
import gleam/time/timestamp.{from_unix_seconds}
import snippets/adapter.{adapter, capabilities}
import snippets/dispatch.{dispatch}
import snippets/headers.{headers}
import snippets/receive_events.{receive_events}
import snippets/settings.{settings}

pub fn tests() -> TestSuite {
  describe("Provider boundary", [
    it("describe the guide adapter before sending a request", fn() {
      // Act
      let actual = capabilities()

      // Assert
      actual
      |> should
      |> be_equal(Capabilities(8192, False, True, False, False, False))
      |> or_fail_with(
        "Expected the operation to describe the guide adapter before sending a request",
      )
    }),
    it("distinguish supported and unsupported model features", fn() {
      // Arrange
      let integration = integration()

      // Act
      let actual = get_capabilities(integration, "stateful")

      // Assert
      actual
      |> should
      |> be_equal(Capabilities(4000, True, False, True, False, True))
      |> or_fail_with(
        "Expected the operation to distinguish supported and unsupported model features",
      )
    }),
    it("avoid supplying an endpoint without a URL override", fn() {
      // Act
      let actual = get_base_url(create_settings())

      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with(
        "Expected the operation to avoid supplying an endpoint without a URL override",
      )
    }),
    it("preserve the guide endpoint", fn() {
      // Act
      let actual = settings()

      // Assert
      actual
      |> should
      |> be_equal(Some("https://example.invalid"))
      |> or_fail_with("Expected the operation to preserve the guide endpoint")
    }),
    it("give only the adapter the registered guide header", fn() {
      // Act
      let actual = headers("example-token")

      // Assert
      actual
      |> should
      |> be_equal([#("authorization", "example-token")])
      |> or_fail_with(
        "Expected the operation to give only the adapter the registered guide header",
      )
    }),
    it("keep repeated header values in registration order", fn() {
      // Arrange
      let settings =
        create_settings()
        |> add_secret_header("x", "a")
        |> add_secret_header("x", "b")

      // Act
      let actual = get_secret_headers(settings)

      // Assert
      actual
      |> should
      |> be_equal([#("x", "a"), #("x", "b")])
      |> or_fail_with(
        "Expected the operation to keep repeated header values in registration order",
      )
    }),
    it("leave a different settings value free of secret headers", fn() {
      // Arrange
      let clean = create_settings()

      // Act
      let actual = get_secret_headers(clean)

      // Assert
      actual
      |> should
      |> be_equal([])
      |> or_fail_with(
        "Expected the operation to leave a different settings value free of secret headers",
      )
    }),
    it("correlate usage and stop with the original request and provider", fn() {
      // Act
      let actual =
        dispatch(request("first", "stateful"), integration(), new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelReceipt(
          "first",
          "example",
          "stateful",
          response("first", "lab"),
        )),
      )
      |> or_fail_with(
        "Expected the operation to correlate usage and stop with the original request and provider",
      )
    }),
    it("keep a second request distinct on the same adapter", fn() {
      // Arrange
      let integration = integration()
      let input = request("other", "stateful")

      // Act
      let actual = run_request(input, integration, events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelReceipt(
          "other",
          "example",
          "stateful",
          response("other", "lab"),
        )),
      )
      |> or_fail_with(
        "Expected the operation to keep a second request distinct on the same adapter",
      )
    }),
    it("preserve a matching reauthorized state", fn() {
      // Arrange
      let input =
        ModelRequest(
          ..request("next", "stateful"),
          state: Some(ProviderState("example", "lab", "previous", ["source"])),
        )

      // Act
      let actual = run_request(input, integration(), events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelReceipt("next", "example", "stateful", response("next", "lab"))),
      )
      |> or_fail_with(
        "Expected the operation to preserve a matching reauthorized state",
      )
    }),
    it("deliver the request reference to its private event subject", fn() {
      // Arrange
      let events = new_subject()
      let assert Ok(_) =
        run_request(
          request("private", "stateful"),
          integration(),
          events: events,
        )

      // Act
      let actual = receive_forever(events)

      // Assert
      actual
      |> should
      |> be_equal(TextDelta("private"))
      |> or_fail_with(
        "Expected the operation to deliver the request reference to its private event subject",
      )
    }),
    it("retain zero and missing quota observations independently", fn() {
      // Arrange
      let assert Ok(receipt) =
        dispatch(request("r", "stateful"), integration(), new_subject())

      // Act
      let actual = receipt.response.rate_observation

      // Assert
      actual
      |> should
      |> be_equal(
        Some(
          RateObservation("scope", from_unix_seconds(4), [
            RateCounter("requests", Some(0), None),
            RateCounter("tokens", None, Some(from_unix_seconds(8))),
          ]),
        ),
      )
      |> or_fail_with(
        "Expected the operation to retain zero and missing quota observations independently",
      )
    }),
    it("reject the wrong provider before calling the adapter", fn() {
      // Arrange
      let input =
        ModelRequest(
          ..request("r", "stateful"),
          model: Model("other", "stateful", ModelOptions([])),
        )

      // Act
      let actual = run_request(input, adapter(), events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Provider or context mismatch",
          AgentError(None, None, ProviderFailed("r", ProviderMismatch)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject the wrong provider before calling the adapter",
      )
    }),
    it("reject a different cache scope before dispatch", fn() {
      // Arrange
      let input =
        ModelRequest(
          ..request("r", "stateful"),
          state: Some(ProviderState("example", "other", "previous", ["source"])),
        )

      // Act
      let actual = run_request(input, adapter(), events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Provider or context mismatch",
          AgentError(None, None, ProviderFailed("r", StateMismatch)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject a different cache scope before dispatch",
      )
    }),
    it("reject a different state provider before dispatch", fn() {
      // Arrange
      let input =
        ModelRequest(
          ..request("r", "stateful"),
          state: Some(ProviderState("other", "lab", "previous", ["source"])),
        )

      // Act
      let actual = run_request(input, adapter(), events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Provider or context mismatch",
          AgentError(None, None, ProviderFailed("r", StateMismatch)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject a different state provider before dispatch",
      )
    }),
    it("refuse returned state with a different cache key", fn() {
      // Arrange
      let input = request("r", "foreign")

      // Act
      let actual = run_request(input, integration(), events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Provider or context mismatch",
          AgentError(None, None, ProviderFailed("r", StateMismatch)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to refuse returned state with a different cache key",
      )
    }),
    it("preserve the guide authentication failure", fn() {
      // Arrange
      let input = request("r", "stateful")

      // Act
      let actual = run_request(input, adapter(), events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Provider request failed",
          AgentError(None, None, ProviderFailed("r", CredentialsRejected)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to preserve the guide authentication failure",
      )
    }),
    it("report overload without initiating another call", fn() {
      // Arrange
      let input = request("r", "busy")

      // Act
      let actual = run_request(input, integration(), events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Unavailable(
          "Provider unavailable",
          AgentError(None, None, ProviderFailed("r", Overloaded)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to report overload without initiating another call",
      )
    }),
    it("preserve a connection failure without showing private details", fn() {
      // Arrange
      let input = request("r", "offline")

      // Act
      let actual = run_request(input, integration(), events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Unavailable(
          "Provider unavailable",
          AgentError(
            None,
            None,
            ProviderFailed("r", ConnectionFailed("private")),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to preserve a connection failure without showing private details",
      )
    }),
    it("keep provider delay evidence without choosing a retry", fn() {
      // Arrange
      let input = request("r", "limited")

      // Act
      let actual = run_request(input, integration(), events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Provider request failed",
          AgentError(None, None, ProviderFailed("r", RateLimited(Some(500)))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to keep provider delay evidence without choosing a retry",
      )
    }),
    it("produce a receipt after a complete terminal event", fn() {
      // Arrange
      let input = request("first", "complete")

      // Act
      let actual = run_request(input, integration(), events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelReceipt(
          "first",
          "example",
          "complete",
          response("first", "lab"),
        )),
      )
      |> or_fail_with(
        "Expected the operation to produce a receipt after a complete terminal event",
      )
    }),
    it("refuse a receipt for a truncated terminal event", fn() {
      // Arrange
      let input = request("second", "interrupted")

      // Act
      let actual = run_request(input, integration(), events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Provider request failed",
          AgentError(
            None,
            None,
            ProviderFailed("second", StreamBroken("Unfinished server event")),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to refuse a receipt for a truncated terminal event",
      )
    }),
    it("avoid inferring lost work from a broken stream", fn() {
      // Arrange
      let input = request("r", "broken")

      // Act
      let actual = run_request(input, integration(), events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Provider request failed",
          AgentError(None, None, ProviderFailed("r", StreamBroken("private"))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to avoid inferring lost work from a broken stream",
      )
    }),
  ])
}

fn request(reference: String, model_id: String) -> ModelRequest {
  ModelRequest(
    reference: reference,
    model: Model("example", model_id, ModelOptions([])),
    instructions: [StableInstructions("base"), CurrentInstructions("current")],
    tools: [ToolDefinition("read", "Look up a record", object([]))],
    messages: [UserMessage([UserText("read")])],
    output: None,
    effort: MediumEffort,
    max_output_tokens: 50,
    cache: NoCache,
    context: ServerContext(False, False),
    state: None,
    cache_key: "lab",
  )
}

fn integration() -> Provider {
  provider(
    name: "example",
    settings: create_settings() |> add_secret_header("private", "token"),
    send: send_request,
    describe: features,
  )
}

fn features(model_id: String) -> Capabilities {
  Capabilities(4000, True, False, True, False, model_id == "stateful")
}

fn send_request(
  settings: ProviderSettings,
  request: ModelRequest,
  events: Subject(ModelEvent),
) -> Result(ModelResponse, ProviderFailure) {
  case get_secret_headers(settings) {
    [#("private", "token")] -> send_response(request, events)
    _ -> Error(CredentialsRejected)
  }
}

fn send_response(
  request: ModelRequest,
  events: Subject(ModelEvent),
) -> Result(ModelResponse, ProviderFailure) {
  send(events, TextDelta(request.reference))
  get_response(request)
}

fn get_response(
  request: ModelRequest,
) -> Result(ModelResponse, ProviderFailure) {
  case request.model.id {
    "busy" -> Error(Overloaded)
    "offline" -> Error(ConnectionFailed("private"))
    "limited" -> Error(RateLimited(Some(500)))
    "broken" -> Error(StreamBroken("private"))
    "complete" -> parse_response(request, <<"\n">>)
    "interrupted" -> parse_response(request, <<>>)
    "foreign" -> Ok(response(request.reference, "other"))
    _ -> Ok(response(request.reference, request.cache_key))
  }
}

fn response(reference: String, scope: String) -> ModelResponse {
  ModelResponse(
    message_id: "message-" <> reference,
    parts: [AssistantText("working"), ToolUse("call", "read", object([]))],
    stop: ToolUseRequested,
    usage: Usage(1, 2, 3, 4, 1, 1),
    state: Some(ProviderState("example", scope, "reply", ["source"])),
    rate_observation: Some(
      RateObservation("scope", from_unix_seconds(4), [
        RateCounter("requests", Some(0), None),
        RateCounter("tokens", None, Some(from_unix_seconds(8))),
      ]),
    ),
  )
}

fn parse_response(
  request: ModelRequest,
  last: BitArray,
) -> Result(ModelResponse, ProviderFailure) {
  use _ <- try(
    receive_events([
      <<"data: private\n\nevent: finish\ndata: do">>,
      <<"ne\n">>,
      last,
    ]),
  )
  Ok(response(request.reference, request.cache_key))
}
