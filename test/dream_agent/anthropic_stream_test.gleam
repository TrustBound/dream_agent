//// Exercise the real framing and decoder with synthetic Messages events.

import dream_agent/failure.{
  CredentialsRejected, InvalidProviderData, Overloaded, RateLimited,
  ResponseUnreadable, StreamBroken, StreamRejected,
}
import dream_agent/message.{
  type Message, AssistantMessage, AssistantText, ToolUse, deserialize_message,
  serialize_message,
}
import dream_agent/money.{microdollars}
import dream_agent/provider.{
  type ModelEvent, ContextFull, EndOfTurn, ModelRefused, ModelResponse,
  OutputTokensReached, PausedByProvider, StopSequenceReached, TextDelta,
  ToolInputDelta, ToolUseRequested,
}
import dream_agent/usage.{Priced, Usage, usage_to_cost}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/bit_array.{from_string}
import gleam/dynamic/decode.{DecodeError}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/json.{
  type Json, UnableToDecode, UnexpectedEndOfInput, bool, int, object,
  preprocessed_array, string, to_string,
}
import gleam/list.{append, reverse}
import gleam/option.{None}
import snippets/rates.{rates}
import snippets/streamed_message.{streamed_message}

pub fn tests() -> TestSuite {
  describe("Anthropic response stream", [
    it(
      "price only the final cumulative cache totals after partial updates",
      fn() {
        // Arrange
        let chunks = [
          begin("assistant", [
            #("cache_creation_input_tokens", int(2)),
            #("cache_read_input_tokens", int(6)),
          ]),
          update([#("cache_creation_input_tokens", int(4))], 5),
          update([#("cache_read_input_tokens", int(10))], 7),
          finish("end_turn"),
          end_event(),
        ]
        // Act
        let assert Ok(response) = streamed_message(chunks, new_subject())
        let assert Priced(usage: observed, amount: amount, ..) =
          usage_to_cost(
            response.usage,
            rates(),
            provider: "example",
            model: "demo",
          )
        let actual = #(observed, amount)
        // Assert
        actual
        |> should
        |> be_equal(#(Usage(7, 12, 4, 10, 1, 0), microdollars(219)))
        |> or_fail_with(
          "Expected each cumulative cache category to be billed once",
        )
      },
    ),
    it(
      "replace an earlier cache write with explicit zero while retaining reads",
      fn() {
        // Arrange
        let chunks = [
          begin("assistant", [
            #("cache_creation_input_tokens", int(2)),
            #("cache_read_input_tokens", int(3)),
          ]),
          update([#("cache_creation_input_tokens", int(0))], 5),
          finish("end_turn"),
          end_event(),
        ]
        // Act
        let assert Ok(response) = streamed_message(chunks, new_subject())
        let assert Priced(usage: observed, amount: amount, ..) =
          usage_to_cost(
            response.usage,
            rates(),
            provider: "example",
            model: "demo",
          )
        let actual = #(observed, amount)
        // Assert
        actual
        |> should
        |> be_equal(#(Usage(7, 12, 0, 3, 1, 0), microdollars(202)))
        |> or_fail_with("Expected no write charge and the retained read charge")
      },
    ),
    it(
      "deliver ordinary text without emitting signed or redacted material",
      fn() {
        // Arrange
        let events = new_subject()
        let assert Ok(_) = streamed_message(signed_turn(), events)
        send(events, TextDelta("end of test"))

        // Act
        let actual = read_deltas(events, [])

        // Assert
        actual
        |> should
        |> be_equal([TextDelta("ready")])
        |> or_fail_with(
          "Expected the operation to deliver ordinary text without emitting signed or redacted material",
        )
      },
    ),
    it("reject a closed thinking block without its signature", fn() {
      // Arrange
      let chunks = [start(), thinking(0), close(0)]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Missing thinking signature")))
      |> or_fail_with(
        "Expected the operation to reject a closed thinking block without its signature",
      )
    }),
    it(
      "keep the stop disposition for an explicitly interrupted thinking block",
      fn() {
        // Arrange
        let chunks = [
          start(),
          thinking(0),
          interrupted(0),
          finish("max_tokens"),
          end_event(),
        ]

        // Act
        let actual = streamed_message(chunks, new_subject())

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(ModelResponse(
            "response",
            [],
            OutputTokensReached,
            Usage(7, 12, 0, 0, 1, 0),
            None,
            None,
          )),
        )
        |> or_fail_with(
          "Expected the operation to keep the stop disposition for an explicitly interrupted thinking block",
        )
      },
    ),
    it("reject a signature from outside a thinking block", fn() {
      // Arrange
      let chunks = [start(), writing(0), signature(0, "unexpected")]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Unexpected content delta")))
      |> or_fail_with(
        "Expected the operation to reject a signature from outside a thinking block",
      )
    }),
    it("reject a second signature attached to one block", fn() {
      // Arrange
      let chunks = [start(), thinking(0), signature(0, "a"), signature(0, "b")]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Unexpected content delta")))
      |> or_fail_with(
        "Expected the operation to reject a second signature attached to one block",
      )
    }),
    it("reject a summary edit after the signature arrives", fn() {
      // Arrange
      let chunks = [
        start(),
        thinking(0),
        signature(0, "a"),
        summary(0, "later"),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Unexpected content delta")))
      |> or_fail_with(
        "Expected the operation to reject a summary edit after the signature arrives",
      )
    }),
    it("reject a populated start instead of losing its contents", fn() {
      // Arrange
      let chunks = [
        start(),
        block(0, "thinking", [#("thinking", string("unexpected"))]),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          InvalidProviderData(
            UnableToDecode([
              DecodeError("empty initial thinking block", "Dict", [
                "content_block",
              ]),
            ]),
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject a populated start instead of losing its contents",
      )
    }),
    it("preserve a message ID and completed text across ping events", fn() {
      // Arrange

      let chunks = [
        start(),
        writing(0),
        words(0, "Hello"),
        words(0, " 👋"),
        close(0),
        event("ping", []),
        finish("end_turn"),
        end_event(),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelResponse(
          "response",
          [AssistantText("Hello 👋")],
          EndOfTurn,
          Usage(7, 12, 0, 0, 1, 0),
          None,
          None,
        )),
      )
      |> or_fail_with(
        "Expected the operation to preserve a message ID and completed text across ping events",
      )
    }),
    it(
      "combine JSON fragments and preserve the order of parallel proposals",
      fn() {
        // Arrange

        let chunks = [
          start(),
          writing(0),
          words(0, "Hello"),
          words(0, " 👋"),
          close(0),
          calling(1, "a"),
          arguments(1, "{"),
          arguments(1, "\"x\":1}"),
          close(1),
          calling(2, "b"),
          close(2),
          finish("tool_use"),
          end_event(),
        ]

        // Act
        let actual = streamed_message(chunks, new_subject())

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(ModelResponse(
            "response",
            [
              AssistantText("Hello 👋"),
              ToolUse("a", "lookup", object([#("x", int(1))])),
              ToolUse("b", "lookup", object([])),
            ],
            ToolUseRequested,
            Usage(7, 12, 0, 0, 1, 2),
            None,
            None,
          )),
        )
        |> or_fail_with(
          "Expected the operation to combine JSON fragments and preserve the order of parallel proposals",
        )
      },
    ),
    it(
      "use the most recent cumulative counts and preserve the prior stop reason",
      fn() {
        // Arrange

        let chunks = [
          start(),
          writing(0),
          words(0, "Hello"),
          words(0, " 👋"),
          close(0),
          update([], 4),
          finish("end_turn"),
          update(
            [
              #("input_tokens", int(8)),
              #("cache_creation_input_tokens", int(3)),
              #("cache_read_input_tokens", int(5)),
            ],
            17,
          ),
          end_event(),
        ]

        // Act
        let actual = streamed_message(chunks, new_subject())

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(ModelResponse(
            "response",
            [AssistantText("Hello 👋")],
            EndOfTurn,
            Usage(8, 17, 3, 5, 1, 0),
            None,
            None,
          )),
        )
        |> or_fail_with(
          "Expected the operation to use the most recent cumulative counts and preserve the prior stop reason",
        )
      },
    ),
    it("retain a reported stop sequence independently of an ordinary end", fn() {
      // Arrange

      let chunks = [
        start(),
        writing(0),
        words(0, "Hello"),
        words(0, " 👋"),
        close(0),
        finish("stop_sequence"),
        end_event(),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelResponse(
          "response",
          [AssistantText("Hello 👋")],
          StopSequenceReached,
          Usage(7, 12, 0, 0, 1, 0),
          None,
          None,
        )),
      )
      |> or_fail_with(
        "Expected the operation to retain a reported stop sequence independently of an ordinary end",
      )
    }),
    it("keep text when the output boundary interrupts a JSON argument", fn() {
      // Arrange

      let chunks = [
        start(),
        writing(0),
        words(0, "Hello"),
        words(0, " 👋"),
        close(0),
        calling(1, "a"),
        arguments(1, "{"),
        close(1),
        finish("max_tokens"),
        end_event(),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelResponse(
          "response",
          [AssistantText("Hello 👋")],
          OutputTokensReached,
          Usage(7, 12, 0, 0, 1, 0),
          None,
          None,
        )),
      )
      |> or_fail_with(
        "Expected the operation to keep text when the output boundary interrupts a JSON argument",
      )
    }),
    it(
      "withhold even a syntactically complete proposal on context exhaustion",
      fn() {
        // Arrange

        let chunks = [
          start(),
          writing(0),
          words(0, "Hello"),
          words(0, " 👋"),
          close(0),
          calling(1, "a"),
          arguments(1, "{"),
          arguments(1, "\"x\":1}"),
          close(1),
          finish("model_context_window_exceeded"),
          end_event(),
        ]

        // Act
        let actual = streamed_message(chunks, new_subject())

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(ModelResponse(
            "response",
            [AssistantText("Hello 👋")],
            ContextFull,
            Usage(7, 12, 0, 0, 1, 0),
            None,
            None,
          )),
        )
        |> or_fail_with(
          "Expected the operation to withhold even a syntactically complete proposal on context exhaustion",
        )
      },
    ),
    it("preserve a refusal after a tool proposal", fn() {
      // Arrange

      let chunks = [
        start(),
        writing(0),
        words(0, "Hello"),
        words(0, " 👋"),
        close(0),
        calling(1, "a"),
        arguments(1, "{"),
        arguments(1, "\"x\":1}"),
        close(1),
        finish("refusal"),
        end_event(),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelResponse(
          "response",
          [AssistantText("Hello 👋")],
          ModelRefused,
          Usage(7, 12, 0, 0, 1, 0),
          None,
          None,
        )),
      )
      |> or_fail_with(
        "Expected the operation to preserve a refusal after a tool proposal",
      )
    }),
    it("preserve a pause without emitting an interrupted text block", fn() {
      // Arrange

      let chunks = [
        start(),
        writing(0),
        words(0, "partial"),
        interrupted(0),
        finish("pause_turn"),
        end_event(),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelResponse(
          "response",
          [],
          PausedByProvider,
          Usage(7, 12, 0, 0, 1, 0),
          None,
          None,
        )),
      )
      |> or_fail_with(
        "Expected the operation to preserve a pause without emitting an interrupted text block",
      )
    }),
    it(
      "keep private cache counters if a final update only supplies output tokens",
      fn() {
        // Arrange

        let chunks = [
          begin("assistant", [
            #("cache_creation_input_tokens", int(2)),
            #("cache_read_input_tokens", int(3)),
          ]),
          finish("end_turn"),
          end_event(),
        ]

        // Act
        let actual = streamed_message(chunks, new_subject())

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(ModelResponse(
            "response",
            [],
            EndOfTurn,
            Usage(7, 12, 2, 3, 1, 0),
            None,
            None,
          )),
        )
        |> or_fail_with(
          "Expected the operation to keep private cache counters if a final update only supplies output tokens",
        )
      },
    ),
    it(
      "withhold all proposals when a completed tool is followed by a partial one",
      fn() {
        // Arrange

        let chunks = [
          start(),
          writing(0),
          words(0, "Hello"),
          words(0, " 👋"),
          close(0),
          calling(1, "a"),
          arguments(1, "{"),
          arguments(1, "\"x\":1}"),
          close(1),
          calling(2, "b"),
          arguments(2, "{"),
          close(2),
          finish("max_tokens"),
          end_event(),
        ]

        // Act
        let actual = streamed_message(chunks, new_subject())

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(ModelResponse(
            "response",
            [AssistantText("Hello 👋")],
            OutputTokensReached,
            Usage(7, 12, 0, 0, 1, 0),
            None,
            None,
          )),
        )
        |> or_fail_with(
          "Expected the operation to withhold all proposals when a completed tool is followed by a partial one",
        )
      },
    ),
    it("retain accumulated input and output only after the last update", fn() {
      // Arrange

      let chunks = [
        start(),
        writing(0),
        words(0, "Hello"),
        words(0, " 👋"),
        close(0),
        finish("end_turn"),
        finish("end_turn"),
        end_event(),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelResponse(
          "response",
          [AssistantText("Hello 👋")],
          EndOfTurn,
          Usage(7, 12, 0, 0, 1, 0),
          None,
          None,
        )),
      )
      |> or_fail_with(
        "Expected the operation to retain accumulated input and output only after the last update",
      )
    }),
    it(
      "reject a missing terminal message even after parsing complete tool input",
      fn() {
        // Arrange

        let chunks = [
          start(),
          writing(0),
          words(0, "Hello"),
          words(0, " 👋"),
          close(0),
          calling(1, "a"),
          arguments(1, "{"),
          arguments(1, "\"x\":1}"),
          close(1),
          finish("tool_use"),
        ]

        // Act
        let actual = streamed_message(chunks, new_subject())

        // Assert
        actual
        |> should
        |> be_equal(Error(StreamBroken("Missing terminal event")))
        |> or_fail_with(
          "Expected the operation to reject a missing terminal message even after parsing complete tool input",
        )
      },
    ),
    it("reject malformed arguments on a tool stop", fn() {
      // Arrange

      let chunks = [
        start(),
        calling(0, "a"),
        arguments(0, "{"),
        close(0),
        finish("tool_use"),
        end_event(),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidProviderData(UnexpectedEndOfInput)))
      |> or_fail_with(
        "Expected the operation to reject malformed arguments on a tool stop",
      )
    }),
    it("distinguish an empty fragment from a tool with no arguments", fn() {
      // Arrange

      let chunks = [
        start(),
        calling(0, "a"),
        arguments(0, ""),
        close(0),
        finish("tool_use"),
        end_event(),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidProviderData(UnexpectedEndOfInput)))
      |> or_fail_with(
        "Expected the operation to distinguish an empty fragment from a tool with no arguments",
      )
    }),
    it("never offer an array as a tool input object", fn() {
      // Arrange

      let chunks = [
        start(),
        calling(0, "a"),
        arguments(0, "[]"),
        close(0),
        finish("tool_use"),
        end_event(),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          InvalidProviderData(UnableToDecode([DecodeError("Dict", "List", [])])),
        ),
      )
      |> or_fail_with(
        "Expected the operation to never offer an array as a tool input object",
      )
    }),
    it("refuse a nonempty initial argument placeholder", fn() {
      // Arrange

      let chunks = [
        start(),
        block(0, "tool_use", [
          #("id", string("a")),
          #("name", string("lookup")),
          #("input", object([#("x", int(1))])),
        ]),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          InvalidProviderData(
            UnableToDecode([
              DecodeError("empty initial tool input", "Dict", ["content_block"]),
            ]),
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to refuse a nonempty initial argument placeholder",
      )
    }),
    it("refuse user content as a model message", fn() {
      // Arrange

      let chunks = [begin("user", [])]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          InvalidProviderData(
            UnableToDecode([
              DecodeError("empty assistant message", "Dict", ["message"]),
            ]),
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to refuse user content as a model message",
      )
    }),
    it("refuse unsupported block types", fn() {
      // Arrange

      let chunks = [start(), block(0, "other", [])]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          InvalidProviderData(
            UnableToDecode([
              DecodeError("supported content block", "Dict", ["content_block"]),
            ]),
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to refuse unsupported block types",
      )
    }),
    it("refuse unsupported deltas", fn() {
      // Arrange

      let chunks = [start(), writing(0), delta(0, "other", "text", "error")]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          InvalidProviderData(
            UnableToDecode([
              DecodeError("supported content delta", "Dict", ["delta"]),
            ]),
          ),
        ),
      )
      |> or_fail_with("Expected the operation to refuse unsupported deltas")
    }),
    it("report an unknown event without skipping data", fn() {
      // Arrange

      let chunks = [event("unrecognized", [])]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          InvalidProviderData(
            UnableToDecode([DecodeError("supported Messages event", "Dict", [])]),
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to report an unknown event without skipping data",
      )
    }),
    it("require the inner payload to agree with its event name", fn() {
      // Arrange

      let chunks = [
        from_string("event: message_stop\ndata: {\"type\":\"ping\"}\n\n"),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(ResponseUnreadable("Event name does not match its payload")),
      )
      |> or_fail_with(
        "Expected the operation to require the inner payload to agree with its event name",
      )
    }),
    it("require a message start before its terminal event", fn() {
      // Arrange

      let chunks = [end_event()]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Unexpected message event")))
      |> or_fail_with(
        "Expected the operation to require a message start before its terminal event",
      )
    }),
    it("reject a repeated start", fn() {
      // Arrange

      let chunks = [start(), start()]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Unexpected message event")))
      |> or_fail_with("Expected the operation to reject a repeated start")
    }),
    it("reject a skipped content position", fn() {
      // Arrange

      let chunks = [start(), writing(1)]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Unexpected content start")))
      |> or_fail_with(
        "Expected the operation to reject a skipped content position",
      )
    }),
    it("reject a block nested in another block", fn() {
      // Arrange

      let chunks = [start(), writing(0), calling(0, "a")]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Unexpected content start")))
      |> or_fail_with(
        "Expected the operation to reject a block nested in another block",
      )
    }),
    it("reject a delta attached to a different position", fn() {
      // Arrange

      let chunks = [start(), writing(0), words(1, "private")]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Wrong content index")))
      |> or_fail_with(
        "Expected the operation to reject a delta attached to a different position",
      )
    }),
    it("reject a text fragment in tool input", fn() {
      // Arrange

      let chunks = [start(), calling(0, "a"), words(0, "private")]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Unexpected content delta")))
      |> or_fail_with(
        "Expected the operation to reject a text fragment in tool input",
      )
    }),
    it("reject a content stop for a different position", fn() {
      // Arrange

      let chunks = [start(), writing(0), close(1)]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Wrong completed content index")))
      |> or_fail_with(
        "Expected the operation to reject a content stop for a different position",
      )
    }),
    it("reject a content stop before its block starts", fn() {
      // Arrange

      let chunks = [start(), close(0)]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Missing content start")))
      |> or_fail_with(
        "Expected the operation to reject a content stop before its block starts",
      )
    }),
    it("prevent a message update from closing an unfinished call", fn() {
      // Arrange

      let chunks = [start(), calling(0, "a"), finish("tool_use")]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Unfinished content block")))
      |> or_fail_with(
        "Expected the operation to prevent a message update from closing an unfinished call",
      )
    }),
    it("reject late changes to a terminal reason", fn() {
      // Arrange

      let chunks = [start(), finish("end_turn"), finish("tool_use")]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Conflicting stop reasons")))
      |> or_fail_with(
        "Expected the operation to reject late changes to a terminal reason",
      )
    }),
    it("require a reason even with a terminal event", fn() {
      // Arrange

      let chunks = [start(), update([], 1), end_event()]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Missing stop reason")))
      |> or_fail_with(
        "Expected the operation to require a reason even with a terminal event",
      )
    }),
    it("refuse to turn a new provider stop into success", fn() {
      // Arrange

      let chunks = [start(), finish("other"), end_event()]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Unknown stop reason")))
      |> or_fail_with(
        "Expected the operation to refuse to turn a new provider stop into success",
      )
    }),
    it("prevent an ordinary stop from releasing a tool call", fn() {
      // Arrange

      let chunks = [
        start(),
        calling(0, "a"),
        close(0),
        finish("end_turn"),
        end_event(),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(ResponseUnreadable("Incomplete turn or missing tool stop")),
      )
      |> or_fail_with(
        "Expected the operation to prevent an ordinary stop from releasing a tool call",
      )
    }),
    it("require a call for a tool stop", fn() {
      // Arrange

      let chunks = [start(), finish("tool_use"), end_event()]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Missing or ambiguous tool call")))
      |> or_fail_with(
        "Expected the operation to require a call for a tool stop",
      )
    }),
    it("reject repeated call IDs before releasing any results", fn() {
      // Arrange

      let chunks = [
        start(),
        calling(0, "a"),
        close(0),
        calling(1, "a"),
        close(1),
        finish("tool_use"),
        end_event(),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Missing or ambiguous tool call")))
      |> or_fail_with(
        "Expected the operation to reject repeated call IDs before releasing any results",
      )
    }),
    it("reject the entire tool batch if one proposal was interrupted", fn() {
      // Arrange

      let chunks = [
        start(),
        calling(0, "a"),
        interrupted(0),
        calling(1, "b"),
        close(1),
        finish("tool_use"),
        end_event(),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Incomplete tool turn")))
      |> or_fail_with(
        "Expected the operation to reject the entire tool batch if one proposal was interrupted",
      )
    }),
    it("retain the provider failure for overloaded error", fn() {
      // Arrange

      let chunks = [
        start(),
        writing(0),
        words(0, "Hello"),
        words(0, " 👋"),
        close(0),
        problem("overloaded_error"),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(Overloaded))
      |> or_fail_with(
        "Expected the operation to retain the provider failure for overloaded error",
      )
    }),
    it("retain the provider failure for rate limit error", fn() {
      // Arrange

      let chunks = [
        start(),
        writing(0),
        words(0, "Hello"),
        words(0, " 👋"),
        close(0),
        problem("rate_limit_error"),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(RateLimited(None)))
      |> or_fail_with(
        "Expected the operation to retain the provider failure for rate limit error",
      )
    }),
    it("retain the provider failure for authentication error", fn() {
      // Arrange

      let chunks = [
        start(),
        writing(0),
        words(0, "Hello"),
        words(0, " 👋"),
        close(0),
        problem("authentication_error"),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(CredentialsRejected))
      |> or_fail_with(
        "Expected the operation to retain the provider failure for authentication error",
      )
    }),
    it("retain the provider failure for custom error", fn() {
      // Arrange

      let chunks = [
        start(),
        writing(0),
        words(0, "Hello"),
        words(0, " 👋"),
        close(0),
        problem("custom_error"),
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamRejected("custom_error", "private")))
      |> or_fail_with(
        "Expected the operation to retain the provider failure for custom error",
      )
    }),
    it("read a text event split inside a multibyte character", fn() {
      // Arrange
      let chunks = [
        start(),
        writing(0),
        words(0, "Hello"),
        ..bytes(words(0, " 👋"), [close(0), finish("end_turn"), end_event()], [])
      ]

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelResponse(
          "response",
          [AssistantText("Hello 👋")],
          EndOfTurn,
          Usage(7, 12, 0, 0, 1, 0),
          None,
          None,
        )),
      )
      |> or_fail_with(
        "Expected the operation to read a text event split inside a multibyte character",
      )
    }),
    it("emit private text and argument deltas in arrival order", fn() {
      // Arrange
      let events = new_subject()
      let assert Ok(_) =
        streamed_message(
          [
            start(),
            writing(0),
            words(0, "Hello"),
            words(0, " 👋"),
            close(0),
            calling(1, "a"),
            arguments(1, "{"),
            arguments(1, "\"x\":1}"),
            close(1),
            finish("tool_use"),
            end_event(),
          ],
          events,
        )
      send(events, TextDelta("end of test"))

      // Act
      let actual = read_deltas(events, [])

      // Assert
      actual
      |> should
      |> be_equal([
        TextDelta("Hello"),
        TextDelta(" 👋"),
        ToolInputDelta("a", "{"),
        ToolInputDelta("a", "\"x\":1}"),
      ])
      |> or_fail_with(
        "Expected the operation to emit private text and argument deltas in arrival order",
      )
    }),
  ])
}

pub fn restored_turn() -> Message {
  let assert Ok(response) = streamed_message(signed_turn(), new_subject())
  let stored = serialize_message(AssistantMessage(response.parts))
  let assert Ok(turn) = deserialize_message(stored)
  turn
}

pub fn structured_chunks(
  prefix: String,
  suffix: String,
  stop: String,
) -> List(BitArray) {
  [
    start(),
    writing(0),
    words(0, prefix),
    words(0, suffix),
    close(0),
    finish(stop),
    end_event(),
  ]
}

pub fn lookup_chunks(input: String, stop: String) -> List(BitArray) {
  [
    start(),
    calling(0, "provider-use"),
    arguments(0, input),
    close(0),
    finish(stop),
    end_event(),
  ]
}

fn signed_turn() -> List(BitArray) {
  [
    start(),
    thinking(0),
    summary(0, "part "),
    summary(0, "one"),
    signature(0, "opaque+/="),
    close(0),
    block(1, "redacted_thinking", [#("data", string("sealed+/="))]),
    close(1),
    block(2, "thinking", [#("thinking", string(""))]),
    summary(2, ""),
    signature(2, "second"),
    close(2),
    writing(3),
    words(3, "ready"),
    close(3),
    calling(4, "one"),
    close(4),
    finish("tool_use"),
    end_event(),
  ]
}

fn thinking(index: Int) -> BitArray {
  block(index, "thinking", [
    #("thinking", string("")),
    #("signature", string("")),
  ])
}

fn summary(index: Int, text: String) -> BitArray {
  delta(index, "thinking_delta", "thinking", text)
}

fn signature(index: Int, value: String) -> BitArray {
  delta(index, "signature_delta", "signature", value)
}

fn read_deltas(
  events: Subject(ModelEvent),
  seen: List(ModelEvent),
) -> List(ModelEvent) {
  case receive_forever(events) {
    TextDelta("end of test") -> reverse(seen)
    next -> read_deltas(events, [next, ..seen])
  }
}

fn event(name: String, fields: List(#(String, Json))) -> BitArray {
  let data = to_string(object([#("type", string(name)), ..fields]))
  from_string("event: " <> name <> "\ndata: " <> data <> "\n\n")
}

fn start() -> BitArray {
  begin("assistant", [])
}

fn begin(role: String, counts: List(#(String, Json))) -> BitArray {
  let usage =
    object([#("input_tokens", int(7)), #("output_tokens", int(1)), ..counts])
  let message =
    object([
      #("role", string(role)),
      #("id", string("response")),
      #("content", preprocessed_array([])),
      #("usage", usage),
    ])
  event("message_start", [#("message", message)])
}

fn block(index: Int, kind: String, fields: List(#(String, Json))) -> BitArray {
  event("content_block_start", [
    #("index", int(index)),
    #("content_block", object([#("type", string(kind)), ..fields])),
  ])
}

fn writing(index: Int) -> BitArray {
  block(index, "text", [#("text", string(""))])
}

fn calling(index: Int, id: String) -> BitArray {
  block(index, "tool_use", [
    #("id", string(id)),
    #("name", string("lookup")),
    #("input", object([])),
  ])
}

fn delta(index: Int, kind: String, key: String, value: String) -> BitArray {
  event("content_block_delta", [
    #("index", int(index)),
    #("delta", object([#("type", string(kind)), #(key, string(value))])),
  ])
}

fn words(index: Int, text: String) -> BitArray {
  delta(index, "text_delta", "text", text)
}

fn arguments(index: Int, input: String) -> BitArray {
  delta(index, "input_json_delta", "partial_json", input)
}

fn close(index: Int) -> BitArray {
  event("content_block_stop", [#("index", int(index))])
}

fn interrupted(index: Int) -> BitArray {
  event("content_block_stop", [
    #("index", int(index)),
    #("incomplete", bool(True)),
  ])
}

fn update(fields: List(#(String, Json)), output: Int) -> BitArray {
  event("message_delta", [
    #("delta", object([])),
    #("usage", object([#("output_tokens", int(output)), ..fields])),
  ])
}

fn finish(reason: String) -> BitArray {
  event("message_delta", [
    #("delta", object([#("stop_reason", string(reason))])),
    #("usage", object([#("output_tokens", int(12))])),
  ])
}

fn end_event() -> BitArray {
  event("message_stop", [])
}

fn problem(code: String) -> BitArray {
  event("error", [
    #(
      "error",
      object([#("type", string(code)), #("message", string("private"))]),
    ),
  ])
}

fn bytes(
  input: BitArray,
  remaining: List(BitArray),
  previous: List(BitArray),
) -> List(BitArray) {
  case input {
    <<byte, rest:bits>> -> bytes(rest, remaining, [<<byte>>, ..previous])
    _ -> append(reverse(previous), remaining)
  }
}
