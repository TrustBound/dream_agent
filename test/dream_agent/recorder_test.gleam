//// Test the recorder from its public surface and physical JSON files.

import dream_agent/failure.{
  ConnectionFailed, CredentialsRejected, InvalidBedrockHost, InvalidModelId,
  InvalidProviderData, InvalidRequest, InvalidSigningRegion, InvalidTextDocument,
  InvalidToolCorrelation, MissingImageDetail, Overloaded, PartialByte,
  ProviderMismatch, RateLimited, RequestRejected, ResponseFailed,
  ResponseUnreadable, ScriptExhausted, ScriptStopped, SpendCapReached,
  StateMismatch, StreamBroken, StreamRejected, UnexpectedRequest,
  UnsupportedCache, UnsupportedContext, UnsupportedDocument, UnsupportedEffort,
  UnsupportedImage, UnsupportedModelOptions, UnsupportedOutput,
  UnsupportedProviderItem, UnsupportedReasoning, UnsupportedTools,
}
import dream_agent/message.{
  AssistantMessage, AssistantText, ProviderItem, Reasoning, UserMessage,
  UserText, create_provider_data,
}
import dream_agent/mock_model.{create_text_reply, create_tool_reply}
import dream_agent/protection.{type Secrets, add_text, create_secrets}
import dream_agent/provider.{
  type ModelRequest, ContextFull, EndOfTurn, MediumEffort, Model, ModelOptions,
  ModelRefused, ModelRequest, ModelResponse, NoCache, OutputTokensReached,
  PausedByProvider, ProviderState, RateCounter, RateObservation,
  ResponseIncomplete, SchemaEnforcementFailed, ServerContext,
  StopSequenceReached, StrictToolDefinition, ToolDefinition, ToolUseRequested,
}
import dream_agent/recorder.{
  type Answer, Interrupted, InvalidRecording, Passthrough, Playback, ReadFailed,
  Record, RecorderStopped, RecordingExhausted, SecretKeyConflict, WriteFailed,
  run_recorded, start_recorder, stop_recorder,
}
import dream_agent/usage.{Usage}
import dream_test/file.{delete, read, write}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{to_string, v7}
import gleam/dynamic/decode.{DecodeError}
import gleam/erlang/process.{
  new_subject, receive_forever, selector_receive_forever, send, spawn,
}
import gleam/json.{
  UnableToDecode, UnexpectedByte, UnexpectedEndOfInput, UnexpectedSequence,
  object, string,
}
import gleam/option.{None, Some}
import gleam/string.{contains, replace}
import gleam/time/timestamp.{from_unix_seconds_and_nanoseconds}
import snippets/embedded_message.{embedded_message}
import snippets/recorded_call.{recorded_call}
import snippets/watch_recording.{watch_recording}

pub fn tests() -> TestSuite {
  describe("Neutral model recording", [
    it("round trip a nested journal message", fn() {
      // Arrange
      let value = AssistantMessage([AssistantText("done")])

      // Act
      let actual = embedded_message(value)

      // Assert
      actual
      |> should
      |> be_equal(Ok(value))
      |> or_fail_with(
        "Expected the operation to round trip a nested journal message",
      )
    }),
    it("reject a missing playback file at start", fn() {
      // Act
      let actual =
        start_recorder(file: path(), mode: Playback, secrets: create_secrets())

      // Assert
      actual
      |> should
      |> be_equal(Error(ReadFailed("enoent")))
      |> or_fail_with(
        "Expected the operation to reject a missing playback file at start",
      )
    }),
    it("reject a truncated recording at start", fn() {
      // Act
      let actual = read_invalid("{")

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRecording(UnexpectedEndOfInput)))
      |> or_fail_with(
        "Expected the operation to reject a truncated recording at start",
      )
    }),
    it("report the operating system error on save", fn() {
      // Act
      let actual =
        recorded_call(
          request(),
          live,
          file: path() <> "/missing.json",
          mode: Record,
          secrets: create_secrets(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(WriteFailed("enoent")))
      |> or_fail_with(
        "Expected the operation to report the operating system error on save",
      )
    }),
    it("leave an existing file untouched during passthrough", fn() {
      // Act
      let actual = pass_through()

      // Assert
      actual
      |> should
      |> be_equal(#(Ok(live(request())), Ok("unchanged")))
      |> or_fail_with(
        "Expected the operation to leave an existing file untouched during passthrough",
      )
    }),
    it("refuse to read or send after stop", fn() {
      // Arrange
      let assert Ok(active) =
        start_recorder(
          file: path(),
          mode: Passthrough,
          secrets: create_secrets(),
        )
      let assert Ok(Nil) = stop_recorder(active)

      // Act
      let actual = run_recorded(request(), active, live: never)

      // Assert
      actual
      |> should
      |> be_equal(Error(RecorderStopped))
      |> or_fail_with(
        "Expected the operation to refuse to read or send after stop",
      )
    }),
    it("detect a repeated close", fn() {
      // Arrange
      let assert Ok(active) =
        start_recorder(
          file: path(),
          mode: Passthrough,
          secrets: create_secrets(),
        )
      let assert Ok(Nil) = stop_recorder(active)

      // Act
      let actual = stop_recorder(active)

      // Assert
      actual
      |> should
      |> be_equal(Error(RecorderStopped))
      |> or_fail_with("Expected the operation to detect a repeated close")
    }),
    it("release the recorder when its owner exits", fn() {
      // Act
      let actual = after_exit()

      // Assert
      actual
      |> should
      |> be_equal(Error(RecorderStopped))
      |> or_fail_with(
        "Expected the operation to release the recorder when its owner exits",
      )
    }),
    it("keep the live outcome if close overtakes its capture", fn() {
      // Act
      let actual = close_during_call()

      // Assert
      actual
      |> should
      |> be_equal(Error(Interrupted(live(request()), RecorderStopped)))
      |> or_fail_with(
        "Expected the operation to keep the live outcome if close overtakes its capture",
      )
    }),
    it("report exhausted playback without a live call", fn() {
      // Arrange
      let file = path()
      let assert Ok(active) =
        start_recorder(file:, mode: Record, secrets: create_secrets())
      let assert Ok(Nil) = stop_recorder(active)

      // Act
      let actual =
        recorded_call(
          request(),
          never,
          file: file,
          mode: Playback,
          secrets: create_secrets(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(RecordingExhausted))
      |> or_fail_with(
        "Expected the operation to report exhausted playback without a live call",
      )
    }),
    it("play a response and a failure in completion order", fn() {
      // Act
      let actual = sequence()

      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(live(request())),
        Ok(Error(Overloaded)),
        Error(RecordingExhausted),
      ))
      |> or_fail_with(
        "Expected the operation to play a response and a failure in completion order",
      )
    }),
    it("play the neutral response with a different model selected", fn() {
      // Act
      let actual = play_as_other_model()

      // Assert
      actual
      |> should
      |> be_equal(Ok(live(request())))
      |> or_fail_with(
        "Expected the operation to play the neutral response with a different model selected",
      )
    }),
    it("return recorded tool arguments without invoking a tool", fn() {
      // Arrange
      let answer =
        Ok(create_tool_reply(
          name: "check",
          arguments: object([#("order", string("A"))]),
          call_id: "action",
          message_id: "reply",
          usage: counts(),
        ))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to return recorded tool arguments without invoking a tool",
      )
    }),
    it("preserve reasoning and opaque provider items", fn() {
      // Arrange
      let data =
        create_provider_data(
          provider: "origin",
          kind: "fixture",
          payload: string("opaque"),
        )
      let answer =
        Ok(ModelResponse(
          "message",
          [Reasoning("explanation", data), ProviderItem(data)],
          EndOfTurn,
          counts(),
          None,
          None,
        ))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve reasoning and opaque provider items",
      )
    }),
    it("retain state provenance and exact rate timestamps", fn() {
      // Arrange
      let time =
        from_unix_seconds_and_nanoseconds(seconds: 100, nanoseconds: 123)
      let state = ProviderState("origin", "scope", "reply", ["source"])
      let observed =
        RateObservation("key", time, [
          RateCounter("requests", Some(17), Some(time)),
          RateCounter("tokens", None, None),
        ])
      let answer =
        Ok(ModelResponse(
          "reply",
          [],
          EndOfTurn,
          counts(),
          Some(state),
          Some(observed),
        ))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to retain state provenance and exact rate timestamps",
      )
    }),
    it("exclude transport options and registered values from a recording", fn() {
      // Act
      let actual = recording_contains_marker()

      // Assert
      actual
      |> should
      |> be_equal(False)
      |> or_fail_with(
        "Expected the operation to exclude transport options and registered values from a recording",
      )
    }),
    it("hide escaped text before replay of a provider failure", fn() {
      // Act
      let actual = protected_failure()

      // Assert
      actual
      |> should
      |> be_equal(Ok(Error(ConnectionFailed("before [secret] after"))))
      |> or_fail_with(
        "Expected the operation to hide escaped text before replay of a provider failure",
      )
    }),
    it("refuse to merge distinct tool properties after redaction", fn() {
      // Act
      let actual = colliding_keys()

      // Assert
      actual
      |> should
      |> be_equal(Error(SecretKeyConflict))
      |> or_fail_with(
        "Expected the operation to refuse to merge distinct tool properties after redaction",
      )
    }),
    it("preserve the unexpected request outcome", fn() {
      // Arrange
      let answer = Error(UnexpectedRequest("other"))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve the unexpected request outcome",
      )
    }),
    it("preserve the script exhausted outcome", fn() {
      // Arrange
      let answer = Error(ScriptExhausted)

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve the script exhausted outcome",
      )
    }),
    it("preserve the script stopped outcome", fn() {
      // Arrange
      let answer = Error(ScriptStopped)

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve the script stopped outcome",
      )
    }),
    it("preserve the rate limited outcome", fn() {
      // Arrange
      let answer = Error(RateLimited(Some(42)))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve the rate limited outcome",
      )
    }),
    it("preserve the spend cap reached outcome", fn() {
      // Arrange
      let answer = Error(SpendCapReached)

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve the spend cap reached outcome",
      )
    }),
    it("preserve the overloaded outcome", fn() {
      // Arrange
      let answer = Error(Overloaded)

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve the overloaded outcome",
      )
    }),
    it("preserve the request rejected outcome", fn() {
      // Arrange
      let answer = Error(RequestRejected(400, "fixture", "unavailable"))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve the request rejected outcome",
      )
    }),
    it("preserve the credentials rejected outcome", fn() {
      // Arrange
      let answer = Error(CredentialsRejected)

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve the credentials rejected outcome",
      )
    }),
    it("preserve the connection failed outcome", fn() {
      // Arrange
      let answer = Error(ConnectionFailed("unavailable"))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve the connection failed outcome",
      )
    }),
    it("preserve the stream broken outcome", fn() {
      // Arrange
      let answer = Error(StreamBroken("unavailable"))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve the stream broken outcome",
      )
    }),
    it("preserve the stream rejected outcome", fn() {
      // Arrange
      let answer = Error(StreamRejected("fixture", "unavailable"))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve the stream rejected outcome",
      )
    }),
    it("preserve the response failed outcome", fn() {
      // Arrange
      let answer = Error(ResponseFailed("call", "fixture", "unavailable"))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve the response failed outcome",
      )
    }),
    it("preserve the response unreadable outcome", fn() {
      // Arrange
      let answer = Error(ResponseUnreadable("unavailable"))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve the response unreadable outcome",
      )
    }),
    it("preserve the provider mismatch outcome", fn() {
      // Arrange
      let answer = Error(ProviderMismatch)

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve the provider mismatch outcome",
      )
    }),
    it("preserve the state mismatch outcome", fn() {
      // Arrange
      let answer = Error(StateMismatch)

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve the state mismatch outcome",
      )
    }),
    it("keep the invalid bedrock host request fault", fn() {
      // Arrange
      let answer = Error(InvalidRequest(InvalidBedrockHost))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the invalid bedrock host request fault",
      )
    }),
    it("keep the invalid signing region request fault", fn() {
      // Arrange
      let answer = Error(InvalidRequest(InvalidSigningRegion))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the invalid signing region request fault",
      )
    }),
    it("keep the invalid model id request fault", fn() {
      // Arrange
      let answer = Error(InvalidRequest(InvalidModelId))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the invalid model id request fault",
      )
    }),
    it("keep the invalid tool correlation request fault", fn() {
      // Arrange
      let answer = Error(InvalidRequest(InvalidToolCorrelation))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the invalid tool correlation request fault",
      )
    }),
    it("keep the missing image detail request fault", fn() {
      // Arrange
      let answer = Error(InvalidRequest(MissingImageDetail))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the missing image detail request fault",
      )
    }),
    it("keep the partial byte request fault", fn() {
      // Arrange
      let answer = Error(InvalidRequest(PartialByte))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the partial byte request fault",
      )
    }),
    it("keep the invalid text document request fault", fn() {
      // Arrange
      let answer = Error(InvalidRequest(InvalidTextDocument))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the invalid text document request fault",
      )
    }),
    it("keep the unsupported document request fault", fn() {
      // Arrange
      let answer = Error(InvalidRequest(UnsupportedDocument))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the unsupported document request fault",
      )
    }),
    it("keep the unsupported reasoning request fault", fn() {
      // Arrange
      let answer = Error(InvalidRequest(UnsupportedReasoning))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the unsupported reasoning request fault",
      )
    }),
    it("keep the unsupported provider item request fault", fn() {
      // Arrange
      let answer = Error(InvalidRequest(UnsupportedProviderItem))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the unsupported provider item request fault",
      )
    }),
    it("keep the unsupported model options request fault", fn() {
      // Arrange
      let answer = Error(InvalidRequest(UnsupportedModelOptions))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the unsupported model options request fault",
      )
    }),
    it("keep the unsupported tools request fault", fn() {
      // Arrange
      let answer = Error(InvalidRequest(UnsupportedTools))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the unsupported tools request fault",
      )
    }),
    it("keep the unsupported effort request fault", fn() {
      // Arrange
      let answer = Error(InvalidRequest(UnsupportedEffort))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the unsupported effort request fault",
      )
    }),
    it("keep the unsupported image request fault", fn() {
      // Arrange
      let answer = Error(InvalidRequest(UnsupportedImage))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the unsupported image request fault",
      )
    }),
    it("keep the unsupported output request fault", fn() {
      // Arrange
      let answer = Error(InvalidRequest(UnsupportedOutput))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the unsupported output request fault",
      )
    }),
    it("keep the unsupported cache request fault", fn() {
      // Arrange
      let answer = Error(InvalidRequest(UnsupportedCache))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the unsupported cache request fault",
      )
    }),
    it("keep the unsupported context request fault", fn() {
      // Arrange
      let answer = Error(InvalidRequest(UnsupportedContext))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the unsupported context request fault",
      )
    }),
    it("keep the provider truncation problem", fn() {
      // Arrange
      let answer = Error(InvalidProviderData(UnexpectedEndOfInput))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the provider truncation problem",
      )
    }),
    it("keep the provider byte problem", fn() {
      // Arrange
      let answer = Error(InvalidProviderData(UnexpectedByte("bad")))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the provider byte problem",
      )
    }),
    it("keep the provider sequence problem", fn() {
      // Arrange
      let answer = Error(InvalidProviderData(UnexpectedSequence("payload")))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the provider sequence problem",
      )
    }),
    it("keep the provider decoding path problem", fn() {
      // Arrange
      let answer =
        Error(
          InvalidProviderData(
            UnableToDecode([DecodeError("text", "array", ["value"])]),
          ),
        )

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to keep the provider decoding path problem",
      )
    }),
    it("preserve end of turn as a stop", fn() {
      // Arrange
      let answer =
        Ok(ModelResponse("reply", [], EndOfTurn, counts(), None, None))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve end of turn as a stop",
      )
    }),
    it("preserve stop sequence reached as a stop", fn() {
      // Arrange
      let answer =
        Ok(ModelResponse("reply", [], StopSequenceReached, counts(), None, None))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve stop sequence reached as a stop",
      )
    }),
    it("preserve tool use requested as a stop", fn() {
      // Arrange
      let answer =
        Ok(ModelResponse("reply", [], ToolUseRequested, counts(), None, None))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve tool use requested as a stop",
      )
    }),
    it("preserve output tokens reached as a stop", fn() {
      // Arrange
      let answer =
        Ok(ModelResponse("reply", [], OutputTokensReached, counts(), None, None))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve output tokens reached as a stop",
      )
    }),
    it("preserve model refused as a stop", fn() {
      // Arrange
      let answer =
        Ok(ModelResponse("reply", [], ModelRefused, counts(), None, None))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve model refused as a stop",
      )
    }),
    it("preserve context full as a stop", fn() {
      // Arrange
      let answer =
        Ok(ModelResponse("reply", [], ContextFull, counts(), None, None))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve context full as a stop",
      )
    }),
    it("preserve paused by provider as a stop", fn() {
      // Arrange
      let answer =
        Ok(ModelResponse("reply", [], PausedByProvider, counts(), None, None))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve paused by provider as a stop",
      )
    }),
    it("preserve schema enforcement failed as a stop", fn() {
      // Arrange
      let answer =
        Ok(ModelResponse(
          "reply",
          [],
          SchemaEnforcementFailed,
          counts(),
          None,
          None,
        ))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve schema enforcement failed as a stop",
      )
    }),
    it("preserve response incomplete some as a stop", fn() {
      // Arrange
      let answer =
        Ok(ModelResponse(
          "reply",
          [],
          ResponseIncomplete(Some("description")),
          counts(),
          None,
          None,
        ))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve response incomplete some as a stop",
      )
    }),
    it("preserve response incomplete none as a stop", fn() {
      // Arrange
      let answer =
        Ok(ModelResponse(
          "reply",
          [],
          ResponseIncomplete(None),
          counts(),
          None,
          None,
        ))

      // Act
      let actual = round_trip(answer)

      // Assert
      actual
      |> should
      |> be_equal(Ok(answer))
      |> or_fail_with(
        "Expected the operation to preserve response incomplete none as a stop",
      )
    }),
    it("reject an unexpected outcome", fn() {
      // Act
      let actual = damaged(Error(Overloaded), "failure", "unrecognized")

      // Assert
      actual
      |> should
      |> be_equal("recorded outcome type")
      |> or_fail_with("Expected the operation to reject an unexpected outcome")
    }),
    it("reject an unknown provider failure", fn() {
      // Act
      let actual = damaged(Error(Overloaded), "overloaded", "anything")

      // Assert
      actual
      |> should
      |> be_equal("recorded failure type")
      |> or_fail_with(
        "Expected the operation to reject an unknown provider failure",
      )
    }),
    it("reject an unknown request fault", fn() {
      // Act
      let actual =
        damaged(
          Error(InvalidRequest(InvalidModelId)),
          "invalid_model_id",
          "bogus",
        )

      // Assert
      actual
      |> should
      |> be_equal("recorded request fault")
      |> or_fail_with(
        "Expected the operation to reject an unknown request fault",
      )
    }),
    it("reject an unknown provider diagnostic", fn() {
      // Act
      let actual =
        damaged(
          Error(InvalidProviderData(UnexpectedEndOfInput)),
          "\"end\"",
          "\"bogus\"",
        )

      // Assert
      actual
      |> should
      |> be_equal("recorded decoding problem")
      |> or_fail_with(
        "Expected the operation to reject an unknown provider diagnostic",
      )
    }),
    it("reject an unknown stop", fn() {
      // Act
      let actual = damaged(live(request()), "end_of_turn", "unrecognized")

      // Assert
      actual
      |> should
      |> be_equal("recorded stop reason")
      |> or_fail_with("Expected the operation to reject an unknown stop")
    }),
    it("reject a non assistant response", fn() {
      // Act
      let actual = damaged(live(request()), "assistant", "user")

      // Assert
      actual
      |> should
      |> be_equal("assistant response")
      |> or_fail_with(
        "Expected the operation to reject a non assistant response",
      )
    }),
  ])
}

fn path() {
  "build/" <> to_string(v7()) <> ".json"
}

fn request() -> ModelRequest {
  ModelRequest(
    reference: "local-call",
    model: Model(
      "example",
      "first",
      ModelOptions([#("transport", string("option-marker"))]),
    ),
    instructions: [],
    tools: [
      ToolDefinition("lookup", "Find an order", object([])),
      StrictToolDefinition("ship", "Ship an order", object([])),
    ],
    messages: [UserMessage([UserText("check private-marker")])],
    output: None,
    effort: MediumEffort,
    max_output_tokens: 50,
    cache: NoCache,
    context: ServerContext(False, False),
    state: None,
    cache_key: "lab",
  )
}

fn counts() {
  Usage(1, 2, 3, 4, 1, 1)
}

fn live(_request: ModelRequest) -> Answer {
  Ok(create_text_reply("done", message_id: "answer", usage: counts()))
}

fn never(_request: ModelRequest) -> Answer {
  panic as "Playback called a live model"
}

fn capture(file: String, answer: Answer, secrets: Secrets) {
  recorded_call(
    request(),
    fn(_request) { answer },
    file:,
    mode: Record,
    secrets:,
  )
}

fn replay(file: String, request: ModelRequest) {
  let result =
    recorded_call(
      request,
      never,
      file:,
      mode: Playback,
      secrets: create_secrets(),
    )
  let assert Ok(Nil) = delete(file)
  result
}

fn round_trip(answer: Answer) {
  let file = path()
  let assert Ok(_outcome) = capture(file, answer, create_secrets())
  replay(file, request())
}

fn read_invalid(data: String) {
  let file = path()
  let assert Ok(Nil) = write(file, data)
  let problem = start_recorder(file:, mode: Playback, secrets: create_secrets())
  let assert Ok(Nil) = delete(file)
  problem
}

fn pass_through() {
  let file = path()
  let assert Ok(Nil) = write(file, "unchanged")
  let outcome =
    recorded_call(
      request(),
      live,
      file:,
      mode: Passthrough,
      secrets: create_secrets(),
    )
  let content = read(file)
  let assert Ok(Nil) = delete(file)
  #(outcome, content)
}

fn after_exit() {
  let ready = new_subject()
  let _owner =
    spawn(fn() {
      let assert Ok(active) =
        start_recorder(
          file: path(),
          mode: Passthrough,
          secrets: create_secrets(),
        )
      let release = new_subject()
      send(ready, #(active, release))
      receive_forever(release)
    })
  let #(active, release) = receive_forever(ready)
  let watcher = watch_recording(active)
  send(release, Nil)
  let _down = selector_receive_forever(watcher)
  stop_recorder(active)
}

fn close_during_call() {
  let file = path()
  let assert Ok(active) =
    start_recorder(file:, mode: Record, secrets: create_secrets())
  let answer =
    run_recorded(request(), active, live: fn(request) {
      let assert Ok(Nil) = stop_recorder(active)
      live(request)
    })
  let assert Ok(Nil) = delete(file)
  answer
}

fn sequence() {
  let file = path()
  let assert Ok(active) =
    start_recorder(file:, mode: Record, secrets: create_secrets())
  let assert Ok(_) = run_recorded(request(), active, live:)
  let assert Ok(_) =
    run_recorded(request(), active, live: fn(_) { Error(Overloaded) })
  let assert Ok(Nil) = stop_recorder(active)
  let assert Ok(playing) =
    start_recorder(file:, mode: Playback, secrets: create_secrets())
  let first = run_recorded(request(), playing, live: never)
  let second = run_recorded(request(), playing, live: never)
  let last = run_recorded(request(), playing, live: never)
  let assert Ok(Nil) = stop_recorder(playing)
  let assert Ok(Nil) = delete(file)
  #(first, second, last)
}

fn play_as_other_model() {
  let file = path()
  let assert Ok(_) = capture(file, live(request()), create_secrets())
  let other = Model("another", "second", ModelOptions([]))
  let original = request()
  replay(file, ModelRequest(..original, model: other))
}

fn recording_contains_marker() {
  let file = path()
  let secrets = create_secrets() |> add_text("private-marker")
  let assert Ok(_) =
    capture(file, Error(ConnectionFailed("secret private-marker")), secrets)
  let assert Ok(data) = read(file)
  let assert Ok(Nil) = delete(file)
  contains(data, "marker")
}

fn protected_failure() {
  let file = path()
  let secrets = create_secrets() |> add_text("my\"key\nhere")
  let assert Ok(_) =
    capture(
      file,
      Error(ConnectionFailed("before my\"key\nhere after")),
      secrets,
    )
  replay(file, request())
}

fn colliding_keys() {
  let arguments =
    object([#("first-key", string("one")), #("next-key", string("two"))])
  let answer =
    Ok(create_tool_reply(
      name: "lookup",
      arguments: arguments,
      call_id: "one",
      message_id: "response",
      usage: counts(),
    ))
  let secrets =
    create_secrets() |> add_text("first-key") |> add_text("next-key")
  capture(path(), answer, secrets)
}

fn damaged(answer: Answer, from: String, to: String) {
  let file = path()
  let assert Ok(_) = capture(file, answer, create_secrets())
  let assert Ok(data) = read(file)
  let assert Ok(Nil) = delete(file)
  let assert Error(InvalidRecording(UnableToDecode([problem, ..]))) =
    read_invalid(replace(data, each: from, with: to))
  problem.expected
}
