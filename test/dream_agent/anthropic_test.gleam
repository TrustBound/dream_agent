//// Offline wire fixtures based on the Anthropic Messages reference and
//// the handle-tool-calls guide linked in the package documentation.

import anthropic_fixture
import dream_agent/anthropic.{serialize_request}
import dream_agent/anthropic_stream_test.{restored_turn}
import dream_agent/error.{AgentError, agent_error_to_dream_error}
import dream_agent/failure.{
  InvalidRequest, InvalidTextDocument, InvalidToolCorrelation, PartialByte,
  ProviderMismatch, StateMismatch, UnsupportedContext, UnsupportedDocument,
  UnsupportedModelOptions, UnsupportedProviderItem, UnsupportedReasoning,
  UnsupportedTools,
}
import dream_agent/history_test.{authorized_turn}
import dream_agent/message.{
  type Message, type ToolOutcome, type ToolResult, AssistantMessage,
  AssistantText, Cancelled, Denied, Failed, Notice, OutcomeUnknown, ProviderItem,
  Reasoning, ResultDocument, ResultImage, ResultText, Succeeded, ToolResult,
  ToolResultMessage, ToolUse, UserDocument, UserImage, UserMessage, UserText,
  create_provider_data,
}
import dream_agent/outcome.{ProviderFailed}
import dream_agent/provider.{
  type ModelRequest, CurrentInstructions, HighEffort, LongCache, LowEffort,
  MaximumEffort, MediumEffort, MemoryToolDefinition, Model, ModelOptions,
  ModelRequest, ProviderState, ServerContext, ShortCache, StableInstructions,
  ToolDefinition,
}
import dream_errors.{Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/json.{object, string}
import gleam/option.{None, Some}
import snippets/anthropic_request.{anthropic_request}

pub fn tests() -> TestSuite {
  describe("Anthropic Messages request", [
    it("use the native file tool only for an explicit memory binding", fn() {
      // Arrange
      let native = MemoryToolDefinition("memory", "fallback", object([]))
      let ordinary = ToolDefinition("memory", "different tool", object([]))
      let input = ModelRequest(..request([question()]), tools: [native])
      let invalid = MemoryToolDefinition("alias", "fallback", object([]))
      // Act
      let assert Ok(body) = serialize_request(input)
      let assert Ok(other) =
        serialize_request(ModelRequest(..input, tools: [ordinary]))
      let actual = #(
        body,
        other,
        serialize_request(ModelRequest(..input, tools: [invalid])),
      )
      // Assert
      let prefix =
        "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,\"output_config\":{\"effort\":\"medium\"},\"tools\":["
      let suffix =
        "],\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"Look up\"}]}]}"
      actual
      |> should
      |> be_equal(#(
        prefix <> "{\"type\":\"memory_20250818\",\"name\":\"memory\"}" <> suffix,
        prefix
          <> "{\"name\":\"memory\",\"description\":\"different tool\",\"input_schema\":{}}"
          <> suffix,
        Error(InvalidRequest(UnsupportedTools)),
      ))
      |> or_fail_with("Do not promote a user-defined tool by matching its name")
    }),
    it(
      "return each original signed and redacted block in order after authorized journal recovery",
      fn() {
        // Arrange
        let turn = restored_turn()
        let input = request([question(), ..authorized_turn(turn)])

        // Act
        let actual = serialize_request(input)

        // Assert
        actual
        |> should
        |> be_equal(Ok(
          "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,"
          <> "\"output_config\":{\"effort\":\"medium\"},"
          <> "\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"Look up\"}]},"
          <> "{\"role\":\"assistant\",\"content\":["
          <> "{\"type\":\"thinking\",\"thinking\":\"part one\",\"signature\":\"opaque+/=\"},"
          <> "{\"type\":\"redacted_thinking\",\"data\":\"sealed+/=\"},"
          <> "{\"type\":\"thinking\",\"thinking\":\"\",\"signature\":\"second\"},"
          <> "{\"type\":\"text\",\"text\":\"ready\"},"
          <> "{\"type\":\"tool_use\",\"id\":\"one\",\"name\":\"lookup\",\"input\":{}}]},"
          <> "{\"role\":\"user\",\"content\":[{\"type\":\"tool_result\",\"tool_use_id\":\"one\","
          <> "\"content\":[{\"type\":\"text\",\"text\":\"public\"}]}]}]}",
        ))
        |> or_fail_with(
          "Expected the operation to return each original signed and redacted block in order after authorized journal recovery",
        )
      },
    ),
    it("refuse a changed summary attached to the original provider proof", fn() {
      // Arrange
      let assert AssistantMessage([Reasoning(_, data), ..]) = restored_turn()
      let input =
        request([question(), AssistantMessage([Reasoning("edited", data)])])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedReasoning)))
      |> or_fail_with(
        "Expected the operation to refuse a changed summary attached to the original provider proof",
      )
    }),
    it("reject a redacted block presented as signed reasoning", fn() {
      // Arrange
      let assert AssistantMessage([_, ProviderItem(data), ..]) = restored_turn()
      let input =
        request([question(), AssistantMessage([Reasoning("private", data)])])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedReasoning)))
      |> or_fail_with(
        "Expected the operation to reject a redacted block presented as signed reasoning",
      )
    }),
    it("reject an unrelated provider item using the redacted label", fn() {
      // Arrange
      let data =
        create_provider_data(
          provider: "other",
          kind: "redacted_thinking",
          payload: string("foreign"),
        )
      let input = request([question(), AssistantMessage([ProviderItem(data)])])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedProviderItem)))
      |> or_fail_with(
        "Expected the operation to reject an unrelated provider item using the redacted label",
      )
    }),
    it(
      "preserve a completed assistant turn without adding a trailing user message",
      fn() {
        // Arrange
        let input =
          request([question(), AssistantMessage([AssistantText("Welcome")])])

        // Act
        let actual = serialize_request(input)

        // Assert
        actual
        |> should
        |> be_equal(Ok(
          "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,"
          <> "\"output_config\":{\"effort\":\"medium\"},"
          <> "\"messages\":[{\"role\":\"user\","
          <> "\"content\":[{\"type\":\"text\",\"text\":\"Look up\"}]},"
          <> "{\"role\":\"assistant\","
          <> "\"content\":[{\"type\":\"text\",\"text\":\"Welcome\"}]}]}",
        ))
        |> or_fail_with(
          "Expected the operation to preserve a completed assistant turn without adding a trailing user message",
        )
      },
    ),
    it(
      "encode a streamed text request with the supplied model and instructions",
      fn() {
        // Act
        let actual = anthropic_request("sample", MediumEffort, 50)

        // Assert
        actual
        |> should
        |> be_equal(Ok(
          "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,"
          <> "\"output_config\":{\"effort\":\"medium\"},"
          <> "\"system\":[{\"type\":\"text\",\"text\":\"Translate into Italian.\"}],"
          <> "\"messages\":[{\"role\":\"user\","
          <> "\"content\":[{\"type\":\"text\",\"text\":\"Good morning\"}]}]}",
        ))
        |> or_fail_with(
          "Expected the operation to encode a streamed text request with the supplied model and instructions",
        )
      },
    ),
    it(
      "keep ordered tools and put stable instructions before current facts",
      fn() {
        // Arrange
        let ticker = object([#("type", string("string"))])
        let schema =
          object([
            #("type", string("object")),
            #("properties", object([#("ticker", ticker)])),
          ])
        let history = [
          question(),
          AssistantMessage([
            AssistantText("Checking"),
            ToolUse("price", "stock", object([#("ticker", string("ABC"))])),
            ToolUse("one", "lookup", object([])),
          ]),
          ToolResultMessage([
            ToolResult("one", "lookup", [ResultText("related")], Succeeded),
            ToolResult("price", "stock", [ResultText("42")], Succeeded),
          ]),
          UserMessage([UserText("continue")]),
        ]
        let request =
          ModelRequest(
            ..request(history),
            effort: HighEffort,
            tools: [
              ToolDefinition("stock", "Get price", schema),
              ToolDefinition(
                "lookup",
                "Look up",
                object([#("type", string("object"))]),
              ),
            ],
            instructions: [
              CurrentInstructions("now"),
              StableInstructions("base"),
              CurrentInstructions("here"),
              StableInstructions("rules"),
            ],
          )

        // Act
        let actual = serialize_request(request)

        // Assert
        actual
        |> should
        |> be_equal(Ok(
          "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,"
          <> "\"output_config\":{\"effort\":\"high\"},"
          <> "\"tools\":[{\"name\":\"stock\",\"description\":\"Get price\","
          <> "\"input_schema\":{\"type\":\"object\",\"properties\":{\"ticker\":{\"type\":\"string\"}}}},"
          <> "{\"name\":\"lookup\",\"description\":\"Look up\","
          <> "\"input_schema\":{\"type\":\"object\"}}],"
          <> "\"system\":[{\"type\":\"text\",\"text\":\"base\"},"
          <> "{\"type\":\"text\",\"text\":\"rules\"},"
          <> "{\"type\":\"text\",\"text\":\"now\"},"
          <> "{\"type\":\"text\",\"text\":\"here\"}],"
          <> "\"messages\":[{\"role\":\"user\","
          <> "\"content\":[{\"type\":\"text\",\"text\":\"Look up\"}]},"
          <> "{\"role\":\"assistant\","
          <> "\"content\":[{\"type\":\"text\",\"text\":\"Checking\"},"
          <> "{\"type\":\"tool_use\",\"id\":\"price\",\"name\":\"stock\",\"input\":{\"ticker\":\"ABC\"}},"
          <> "{\"type\":\"tool_use\",\"id\":\"one\",\"name\":\"lookup\",\"input\":{}}]},"
          <> "{\"role\":\"user\","
          <> "\"content\":[{\"type\":\"tool_result\","
          <> "\"tool_use_id\":\"one\","
          <> "\"content\":[{\"type\":\"text\",\"text\":\"related\"}]},"
          <> "{\"type\":\"tool_result\","
          <> "\"tool_use_id\":\"price\","
          <> "\"content\":[{\"type\":\"text\",\"text\":\"42\"}]},"
          <> "{\"type\":\"text\",\"text\":\"continue\"}]}]}",
        ))
        |> or_fail_with(
          "Expected the operation to keep ordered tools and put stable instructions before current facts",
        )
      },
    ),
    it(
      "combine consecutive user messages without changing the prior assistant turn",
      fn() {
        // Arrange
        let turns = [
          question(),
          AssistantMessage([AssistantText("Hi")]),
          UserMessage([UserText("first")]),
          UserMessage([UserText("second")]),
        ]
        let input = ModelRequest(..request(turns), effort: LowEffort)

        // Act
        let actual = serialize_request(input)

        // Assert
        actual
        |> should
        |> be_equal(Ok(
          "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,"
          <> "\"output_config\":{\"effort\":\"low\"},"
          <> "\"messages\":[{\"role\":\"user\","
          <> "\"content\":[{\"type\":\"text\",\"text\":\"Look up\"}]},"
          <> "{\"role\":\"assistant\","
          <> "\"content\":[{\"type\":\"text\",\"text\":\"Hi\"}]},"
          <> "{\"role\":\"user\","
          <> "\"content\":[{\"type\":\"text\",\"text\":\"first\"},"
          <> "{\"type\":\"text\",\"text\":\"second\"}]}]}",
        ))
        |> or_fail_with(
          "Expected the operation to combine consecutive user messages without changing the prior assistant turn",
        )
      },
    ),
    it("preserve an explicitly empty user content array", fn() {
      // Act
      let actual = serialize_request(request([UserMessage([])]))

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,"
        <> "\"output_config\":{\"effort\":\"medium\"},"
        <> "\"messages\":[{\"role\":\"user\","
        <> "\"content\":[]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to preserve an explicitly empty user content array",
      )
    }),
    it(
      "preserve a notice as labeled data outside the system instructions",
      fn() {
        // Arrange
        let input =
          ModelRequest(
            ..request([UserMessage([Notice("peer", "status")])]),
            effort: MaximumEffort,
          )

        // Act
        let actual = serialize_request(input)

        // Assert
        actual
        |> should
        |> be_equal(Ok(
          "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,"
          <> "\"output_config\":{\"effort\":\"max\"},"
          <> "\"messages\":[{\"role\":\"user\","
          <> "\"content\":[{\"type\":\"text\",\"text\":\"{\\\"type\\\":\\\"notice\\\",\\\"from\\\":\\\"peer\\\",\\\"text\\\":\\\"status\\\"}\"}]}]}",
        ))
        |> or_fail_with(
          "Expected the operation to preserve a notice as labeled data outside the system instructions",
        )
      },
    ),
    it("encode images and PDF documents from both sides of a tool call", fn() {
      // Arrange
      let files =
        UserMessage([
          UserImage("image/png", <<255>>),
          UserDocument("text/plain", "memo", <<"ok">>),
        ])
      let returned =
        ToolResult(
          "one",
          "lookup",
          [
            ResultImage("image/jpeg", <<1, 2>>),
            ResultDocument("application/pdf", "report", <<"%PDF">>),
          ],
          Succeeded,
        )
      let input = request([files, proposal(), ToolResultMessage([returned])])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,"
        <> "\"output_config\":{\"effort\":\"medium\"},"
        <> "\"messages\":[{\"role\":\"user\","
        <> "\"content\":[{\"type\":\"image\","
        <> "\"source\":{\"type\":\"base64\",\"media_type\":\"image/png\",\"data\":\"/w==\"}},"
        <> "{\"type\":\"document\",\"title\":\"memo\","
        <> "\"source\":{\"type\":\"text\",\"media_type\":\"text/plain\",\"data\":\"ok\"}}]},"
        <> "{\"role\":\"assistant\","
        <> "\"content\":[{\"type\":\"tool_use\",\"id\":\"one\",\"name\":\"lookup\",\"input\":{}}]},"
        <> "{\"role\":\"user\","
        <> "\"content\":[{\"type\":\"tool_result\","
        <> "\"tool_use_id\":\"one\","
        <> "\"content\":[{\"type\":\"image\","
        <> "\"source\":{\"type\":\"base64\",\"media_type\":\"image/jpeg\",\"data\":\"AQI=\"}},"
        <> "{\"type\":\"document\",\"title\":\"report\","
        <> "\"source\":{\"type\":\"base64\",\"media_type\":\"application/pdf\",\"data\":\"JVBERg==\"}}]}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to encode images and PDF documents from both sides of a tool call",
      )
    }),
    it("report an observed empty success without inventing text", fn() {
      // Act
      let actual = serialize_request(outcome(Succeeded))

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,"
        <> "\"output_config\":{\"effort\":\"medium\"},"
        <> "\"messages\":[{\"role\":\"user\","
        <> "\"content\":[{\"type\":\"text\",\"text\":\"Look up\"}]},"
        <> "{\"role\":\"assistant\","
        <> "\"content\":[{\"type\":\"tool_use\",\"id\":\"one\",\"name\":\"lookup\",\"input\":{}}]},"
        <> "{\"role\":\"user\","
        <> "\"content\":[{\"type\":\"tool_result\","
        <> "\"tool_use_id\":\"one\"}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to report an observed empty success without inventing text",
      )
    }),
    it("mark a failed tool without changing the returned content", fn() {
      // Arrange
      let input =
        request([
          question(),
          proposal(),
          ToolResultMessage([
            ToolResult("one", "lookup", [ResultText("problem")], Failed),
          ]),
        ])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,"
        <> "\"output_config\":{\"effort\":\"medium\"},"
        <> "\"messages\":[{\"role\":\"user\","
        <> "\"content\":[{\"type\":\"text\",\"text\":\"Look up\"}]},"
        <> "{\"role\":\"assistant\","
        <> "\"content\":[{\"type\":\"tool_use\",\"id\":\"one\",\"name\":\"lookup\",\"input\":{}}]},"
        <> "{\"role\":\"user\","
        <> "\"content\":[{\"type\":\"tool_result\","
        <> "\"tool_use_id\":\"one\",\"is_error\":true,"
        <> "\"content\":[{\"type\":\"text\",\"text\":\"problem\"}]}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to mark a failed tool without changing the returned content",
      )
    }),
    it("omit private names and reasons when signaling denial", fn() {
      // Act
      let actual = serialize_request(outcome(Denied("admin", "secret")))

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,"
        <> "\"output_config\":{\"effort\":\"medium\"},"
        <> "\"messages\":[{\"role\":\"user\","
        <> "\"content\":[{\"type\":\"text\",\"text\":\"Look up\"}]},"
        <> "{\"role\":\"assistant\","
        <> "\"content\":[{\"type\":\"tool_use\",\"id\":\"one\",\"name\":\"lookup\",\"input\":{}}]},"
        <> "{\"role\":\"user\","
        <> "\"content\":[{\"type\":\"tool_result\","
        <> "\"tool_use_id\":\"one\",\"is_error\":true,"
        <> "\"content\":[{\"type\":\"text\",\"text\":\"Tool call denied.\"}]}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to omit private names and reasons when signaling denial",
      )
    }),
    it("omit private names and reasons when signaling cancellation", fn() {
      // Act
      let actual = serialize_request(outcome(Cancelled("admin", "secret")))

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,"
        <> "\"output_config\":{\"effort\":\"medium\"},"
        <> "\"messages\":[{\"role\":\"user\","
        <> "\"content\":[{\"type\":\"text\",\"text\":\"Look up\"}]},"
        <> "{\"role\":\"assistant\","
        <> "\"content\":[{\"type\":\"tool_use\",\"id\":\"one\",\"name\":\"lookup\",\"input\":{}}]},"
        <> "{\"role\":\"user\","
        <> "\"content\":[{\"type\":\"tool_result\","
        <> "\"tool_use_id\":\"one\",\"is_error\":true,"
        <> "\"content\":[{\"type\":\"text\",\"text\":\"Tool call cancelled.\"}]}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to omit private names and reasons when signaling cancellation",
      )
    }),
    it("describe uncertainty without asserting that the effect failed", fn() {
      // Act
      let actual = serialize_request(outcome(OutcomeUnknown))

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,"
        <> "\"output_config\":{\"effort\":\"medium\"},"
        <> "\"messages\":[{\"role\":\"user\","
        <> "\"content\":[{\"type\":\"text\",\"text\":\"Look up\"}]},"
        <> "{\"role\":\"assistant\","
        <> "\"content\":[{\"type\":\"tool_use\",\"id\":\"one\",\"name\":\"lookup\",\"input\":{}}]},"
        <> "{\"role\":\"user\","
        <> "\"content\":[{\"type\":\"tool_result\","
        <> "\"tool_use_id\":\"one\","
        <> "\"content\":[{\"type\":\"text\",\"text\":\"Outcome unknown. The action may have taken effect.\"}]}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to describe uncertainty without asserting that the effect failed",
      )
    }),
    it("map a local encoding refusal to a typed invalid request", fn() {
      // Arrange
      let cause =
        AgentError(
          None,
          None,
          ProviderFailed("turn", InvalidRequest(InvalidToolCorrelation)),
        )

      // Act
      let actual = agent_error_to_dream_error(cause)

      // Assert
      actual
      |> should
      |> be_equal(Invalid("Invalid provider request", cause))
      |> or_fail_with(
        "Expected the operation to map a local encoding refusal to a typed invalid request",
      )
    }),
    it("reject an unfinished call at the end of the history", fn() {
      // Arrange

      let input = request([question(), proposal()])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidToolCorrelation)))
      |> or_fail_with(
        "Expected the operation to reject an unfinished call at the end of the history",
      )
    }),
    it("reject a user turn between call and result", fn() {
      // Arrange

      let input = request([question(), proposal(), question(), answer()])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidToolCorrelation)))
      |> or_fail_with(
        "Expected the operation to reject a user turn between call and result",
      )
    }),
    it("reject another assistant turn while a call is unresolved", fn() {
      // Arrange

      let input =
        request([
          question(),
          proposal(),
          AssistantMessage([AssistantText("next")]),
          answer(),
        ])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidToolCorrelation)))
      |> or_fail_with(
        "Expected the operation to reject another assistant turn while a call is unresolved",
      )
    }),
    it("refuse an observation with no preceding proposal", fn() {
      // Arrange

      let input = request([question(), answer()])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidToolCorrelation)))
      |> or_fail_with(
        "Expected the operation to refuse an observation with no preceding proposal",
      )
    }),
    it("refuse an empty result batch", fn() {
      // Arrange

      let input = request([question(), ToolResultMessage([])])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidToolCorrelation)))
      |> or_fail_with("Expected the operation to refuse an empty result batch")
    }),
    it("refuse an observation mislabeled with another tool", fn() {
      // Arrange

      let input =
        request([
          question(),
          proposal(),
          ToolResultMessage([ToolResult("one", "other", [], Succeeded)]),
        ])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidToolCorrelation)))
      |> or_fail_with(
        "Expected the operation to refuse an observation mislabeled with another tool",
      )
    }),
    it("refuse a repeated observation", fn() {
      // Arrange

      let input =
        request([
          question(),
          proposal(),
          ToolResultMessage([observation(), observation()]),
        ])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidToolCorrelation)))
      |> or_fail_with("Expected the operation to refuse a repeated observation")
    }),
    it("refuse two proposals with the same correlation ID", fn() {
      // Arrange

      let input =
        request([
          question(),
          AssistantMessage([
            ToolUse("one", "lookup", object([])),
            ToolUse("one", "other", object([])),
          ]),
          answer(),
        ])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidToolCorrelation)))
      |> or_fail_with(
        "Expected the operation to refuse two proposals with the same correlation ID",
      )
    }),
    it("require the entire preceding batch", fn() {
      // Arrange

      let input =
        request([
          question(),
          AssistantMessage([
            ToolUse("one", "lookup", object([])),
            ToolUse("second", "other", object([])),
          ]),
          answer(),
        ])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidToolCorrelation)))
      |> or_fail_with(
        "Expected the operation to require the entire preceding batch",
      )
    }),
    it("reject a partial image byte before encoding", fn() {
      // Arrange

      let input =
        request([UserMessage([UserImage("image/png", <<1:size(1)>>)])])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(PartialByte)))
      |> or_fail_with(
        "Expected the operation to reject a partial image byte before encoding",
      )
    }),
    it("refuse a partial byte in a plain text document", fn() {
      // Arrange

      let input =
        request([
          UserMessage([UserDocument("text/plain", "text", <<1:size(1)>>)]),
        ])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidTextDocument)))
      |> or_fail_with(
        "Expected the operation to refuse a partial byte in a plain text document",
      )
    }),
    it("refuse a malformed UTF-8 document", fn() {
      // Arrange

      let input =
        request([UserMessage([UserDocument("text/plain", "text", <<255>>)])])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidTextDocument)))
      |> or_fail_with(
        "Expected the operation to refuse a malformed UTF-8 document",
      )
    }),
    it("reject an unsupported document returned by a tool", fn() {
      // Arrange

      let input =
        request([
          question(),
          proposal(),
          ToolResultMessage([
            ToolResult(
              "one",
              "lookup",
              [ResultDocument("application/zip", "archive", <<1>>)],
              Succeeded,
            ),
          ]),
        ])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedDocument)))
      |> or_fail_with(
        "Expected the operation to reject an unsupported document returned by a tool",
      )
    }),
    it("refuse reasoning without a supported signature binding", fn() {
      // Arrange
      let data =
        create_provider_data(
          provider: "anthropic",
          kind: "thinking",
          payload: string("secret"),
        )
      let input =
        request([question(), AssistantMessage([Reasoning("private", data)])])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedReasoning)))
      |> or_fail_with(
        "Expected the operation to refuse reasoning without a supported signature binding",
      )
    }),
    it("refuse an opaque item from another provider", fn() {
      // Arrange
      let data =
        create_provider_data(
          provider: "other",
          kind: "extra",
          payload: string("private"),
        )
      let input = request([question(), AssistantMessage([ProviderItem(data)])])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedProviderItem)))
      |> or_fail_with(
        "Expected the operation to refuse an opaque item from another provider",
      )
    }),
    it("refuse a foreign model before returning a body", fn() {
      // Arrange
      let input =
        ModelRequest(
          ..request([question()]),
          model: Model("other", "sample", ModelOptions([])),
        )

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(ProviderMismatch))
      |> or_fail_with(
        "Expected the operation to refuse a foreign model before returning a body",
      )
    }),
    it("refuse a previous response handle before returning a body", fn() {
      // Arrange
      let input =
        ModelRequest(
          ..request([question()]),
          state: Some(ProviderState("anthropic", "lab", "previous", [])),
        )

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with(
        "Expected the operation to refuse a previous response handle before returning a body",
      )
    }),
    it("refuse unhandled custom options before returning a body", fn() {
      // Arrange
      let input =
        ModelRequest(
          ..request([question()]),
          model: Model(
            "anthropic",
            "sample",
            ModelOptions([#("stream", string("false"))]),
          ),
        )

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedModelOptions)))
      |> or_fail_with(
        "Expected the operation to refuse unhandled custom options before returning a body",
      )
    }),
    it("mark stable sections and the moving prefix for 5m", fn() {
      // Arrange
      let input =
        ModelRequest(
          ..request([question()]),
          cache: ShortCache,
          tools: [
            ToolDefinition("a", "A", object([])),
            ToolDefinition("b", "B", object([])),
          ],
          instructions: [
            StableInstructions("one"),
            StableInstructions("two"),
            CurrentInstructions("today"),
          ],
        )
      let expected =
        "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,\"cache_control\":{\"type\":\"ephemeral\",\"ttl\":\"5m\"},\"output_config\":{\"effort\":\"medium\"},\"tools\":[{\"name\":\"a\",\"description\":\"A\",\"input_schema\":{}},{\"name\":\"b\",\"description\":\"B\",\"input_schema\":{},\"cache_control\":{\"type\":\"ephemeral\",\"ttl\":\"5m\"}}],\"system\":[{\"type\":\"text\",\"text\":\"one\"},{\"type\":\"text\",\"text\":\"two\",\"cache_control\":{\"type\":\"ephemeral\",\"ttl\":\"5m\"}},{\"type\":\"text\",\"text\":\"today\"}],\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"Look up\"}]}]}"
      // Act
      let actual = serialize_request(input)
      // Assert
      actual
      |> should
      |> be_equal(Ok(expected))
      |> or_fail_with(
        "Keep the direct lifetime consistent without marking changing instructions explicitly",
      )
    }),
    it("mark stable sections and the moving prefix for 1h", fn() {
      // Arrange
      let input =
        ModelRequest(
          ..request([question()]),
          cache: LongCache,
          tools: [
            ToolDefinition("a", "A", object([])),
            ToolDefinition("b", "B", object([])),
          ],
          instructions: [
            StableInstructions("one"),
            StableInstructions("two"),
            CurrentInstructions("today"),
          ],
        )
      let expected =
        "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,\"cache_control\":{\"type\":\"ephemeral\",\"ttl\":\"1h\"},\"output_config\":{\"effort\":\"medium\"},\"tools\":[{\"name\":\"a\",\"description\":\"A\",\"input_schema\":{}},{\"name\":\"b\",\"description\":\"B\",\"input_schema\":{},\"cache_control\":{\"type\":\"ephemeral\",\"ttl\":\"1h\"}}],\"system\":[{\"type\":\"text\",\"text\":\"one\"},{\"type\":\"text\",\"text\":\"two\",\"cache_control\":{\"type\":\"ephemeral\",\"ttl\":\"1h\"}},{\"type\":\"text\",\"text\":\"today\"}],\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"Look up\"}]}]}"
      // Act
      let actual = serialize_request(input)
      // Assert
      actual
      |> should
      |> be_equal(Ok(expected))
      |> or_fail_with(
        "Keep the direct lifetime consistent without marking changing instructions explicitly",
      )
    }),
    it("move the cache point even without tools or instructions", fn() {
      // Arrange
      let input = ModelRequest(..request([question()]), cache: ShortCache)
      let expected =
        "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,\"cache_control\":{\"type\":\"ephemeral\",\"ttl\":\"5m\"},\"output_config\":{\"effort\":\"medium\"},\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"Look up\"}]}]}"
      // Act
      let actual = serialize_request(input)
      // Assert
      actual
      |> should
      |> be_equal(Ok(expected))
      |> or_fail_with(
        "Keep the direct lifetime consistent without marking changing instructions explicitly",
      )
    }),
    it("refuse unsupported server edits before returning a body", fn() {
      // Arrange
      let input =
        ModelRequest(
          ..request([question()]),
          context: ServerContext(False, True),
        )

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedContext)))
      |> or_fail_with(
        "Expected the operation to refuse unsupported server edits before returning a body",
      )
    }),
  ])
}

pub fn request(messages: List(Message)) -> ModelRequest {
  anthropic_fixture.request(messages)
}

fn question() -> Message {
  UserMessage([UserText("Look up")])
}

fn proposal() -> Message {
  AssistantMessage([ToolUse("one", "lookup", object([]))])
}

fn observation() -> ToolResult {
  ToolResult("one", "lookup", [], Succeeded)
}

fn answer() -> Message {
  ToolResultMessage([observation()])
}

fn outcome(status: ToolOutcome) -> ModelRequest {
  request([
    question(),
    proposal(),
    ToolResultMessage([ToolResult(..observation(), outcome: status)]),
  ])
}
