//// Independent binary fixtures built with struct, zlib and Base64. Drive
//// the signed adapter through the public provider with no live credentials.

import dream_agent/bedrock.{
  type Profile, type Runtime, ClaudeMessages, ConverseMessages, OrdinaryTools,
  Profile, ResponseBody, Runtime, StrictTools, WithoutTools,
  create_bedrock_model, create_bedrock_provider, create_credentials,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  type ProviderFailure, type RequestFault, ConnectionFailed, InvalidProviderData,
  InvalidRequest, InvalidToolCorrelation, ResponseUnreadable, StateMismatch,
  StreamBroken, StreamRejected, UnsupportedCache, UnsupportedContext,
  UnsupportedDocument, UnsupportedEffort, UnsupportedImage,
  UnsupportedModelOptions, UnsupportedOutput, UnsupportedProviderItem,
  UnsupportedReasoning, UnsupportedTools,
}
import dream_agent/message.{
  type ResultPart, type ToolOutcome, AssistantMessage, AssistantText, Cancelled,
  Denied, Failed, Notice, OutcomeUnknown, ProviderItem, Reasoning,
  ResultDocument, ResultImage, ResultText, Succeeded, ToolResult,
  ToolResultMessage, ToolUse, UserDocument, UserImage, UserMessage, UserText,
  create_provider_data,
}
import dream_agent/outcome.{ProviderFailed}
import dream_agent/provider.{
  type Effort, type ModelReceipt, type ModelRequest, type ModelResponse,
  type StopReason, Capabilities, ContextFull, CurrentInstructions, EndOfTurn,
  HighEffort, LongCache, MaximumEffort, MediumEffort, Model, ModelOptions,
  ModelReceipt, ModelRequest, ModelResponse, NoCache, OutputTokensReached,
  ProviderState, ResponseIncomplete, ServerContext, ShortCache,
  StableInstructions, StopSequenceReached, StrictToolDefinition, ToolDefinition,
  ToolUseRequested, get_capabilities,
}
import dream_agent/usage.{Usage}
import dream_errors.{type Error}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/bit_array.{base64_decode, from_string}
import gleam/dynamic/decode.{DecodeError}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/json.{
  type Json, UnableToDecode, UnexpectedEndOfInput, object, string,
}
import gleam/list.{each, map, reverse}
import gleam/option.{type Option, None, Some}
import gleam/time/timestamp.{parse_rfc3339}
import snippets/bedrock_provider.{bedrock_provider}

type Action {
  Sent(path: String, body: BitArray)
  Closed
  End
}

type Reply =
  Result(ModelReceipt, Error(AgentError))

type Fragment =
  Result(Option(BitArray), ProviderFailure)

pub fn tests() -> TestSuite {
  describe("Bedrock provider", [
    it(
      "report the model context and structured output without claiming automatic caching or stored context",
      fn() {
        // Arrange
        let provider =
          create_bedrock_provider(runtime(profile(), "aws", [], new_subject()))

        // Act
        let actual = get_capabilities(provider, "regional:1")

        // Assert
        actual
        |> should
        |> be_equal(Capabilities(1000, False, True, False, False, False))
        |> or_fail_with(
          "Expected the operation to report the model context and structured output without claiming automatic caching or stored context",
        )
      },
    ),
    it(
      "sign the configured model path and close the response once at EOF",
      fn() {
        // Act
        let actual = capture(input())

        // Assert
        actual
        |> should
        |> be_equal(sent(
          "{\"inferenceConfig\":{\"maxTokens\":50},\"messages\":[{\"role\":\"user\",\"content\":[{\"text\":\"hi\"}]}]}",
        ))
        |> or_fail_with(
          "Expected the operation to sign the configured model path and close the response once at EOF",
        )
      },
    ),
    it("close the response once when the transport fails", fn() {
      // Act
      let actual =
        observe(input(), profile(), "aws", [Error(ConnectionFailed("lost"))])

      // Assert
      actual
      |> should
      |> be_equal(#(
        failure(ConnectionFailed("lost")),
        sent(
          "{\"inferenceConfig\":{\"maxTokens\":50},\"messages\":[{\"role\":\"user\",\"content\":[{\"text\":\"hi\"}]}]}",
        ),
      ))
      |> or_fail_with(
        "Expected the operation to close the response once when the transport fails",
      )
    }),
    it("close a stream with no request identity", fn() {
      // Act
      let actual = observe(input(), profile(), "", [])

      // Assert
      actual
      |> should
      |> be_equal(#(
        failure(ResponseUnreadable("Missing Bedrock request ID")),
        sent(
          "{\"inferenceConfig\":{\"maxTokens\":50},\"messages\":[{\"role\":\"user\",\"content\":[{\"text\":\"hi\"}]}]}",
        ),
      ))
      |> or_fail_with(
        "Expected the operation to close a stream with no request identity",
      )
    }),
    it(
      "encode the requested schema, strict tools, model settings and stable prefix checkpoints",
      fn() {
        // Arrange
        let schema = object([#("type", string("object"))])
        let request =
          ModelRequest(
            ..input(),
            instructions: [
              CurrentInstructions("late"),
              StableInstructions("early"),
            ],
            tools: [
              ToolDefinition("a", "desc", schema),
              StrictToolDefinition("b", "desc", schema),
            ],
            output: Some(schema),
            effort: HighEffort,
            cache: ShortCache,
          )

        // Act
        let actual = capture(request)

        // Assert
        actual
        |> should
        |> be_equal(sent(
          "{\"inferenceConfig\":{\"maxTokens\":50},\"messages\":[{\"role\":\"user\",\"content\":[{\"text\":\"hi\"}]}],\"system\":[{\"text\":\"early\"},{\"cachePoint\":{\"type\":\"default\"}},{\"text\":\"late\"}],\"toolConfig\":{\"tools\":[{\"toolSpec\":{\"name\":\"a\",\"description\":\"desc\",\"inputSchema\":{\"json\":{\"type\":\"object\"}}}},{\"toolSpec\":{\"name\":\"b\",\"description\":\"desc\",\"inputSchema\":{\"json\":{\"type\":\"object\"}},\"strict\":true}},{\"cachePoint\":{\"type\":\"default\"}}]},\"outputConfig\":{\"textFormat\":{\"type\":\"json_schema\",\"structure\":{\"jsonSchema\":{\"schema\":\"{\\\"type\\\":\\\"object\\\"}\"}}}},\"additionalModelRequestFields\":{\"effort\":\"high\"}}",
        ))
        |> or_fail_with(
          "Expected the operation to encode the requested schema, strict tools, model settings and stable prefix checkpoints",
        )
      },
    ),
    it(
      "keep changing instructions and quoted notices outside cache checkpoints",
      fn() {
        // Act
        let actual =
          capture(
            ModelRequest(
              ..input(),
              instructions: [CurrentInstructions("late")],
              messages: [UserMessage([Notice("bot", "hello")])],
              cache: LongCache,
            ),
          )

        // Assert
        actual
        |> should
        |> be_equal(sent(
          "{\"inferenceConfig\":{\"maxTokens\":50},\"messages\":[{\"role\":\"user\",\"content\":[{\"text\":\"{\\\"type\\\":\\\"notice\\\",\\\"from\\\":\\\"bot\\\",\\\"text\\\":\\\"hello\\\"}\"}]}],\"system\":[{\"text\":\"late\"}]}",
        ))
        |> or_fail_with(
          "Expected the operation to keep changing instructions and quoted notices outside cache checkpoints",
        )
      },
    ),
    it("omit checkpoints on stable instructions when caching is off", fn() {
      // Act
      let actual =
        capture(
          ModelRequest(..input(), instructions: [StableInstructions("stable")]),
        )

      // Assert
      actual
      |> should
      |> be_equal(sent(
        "{\"inferenceConfig\":{\"maxTokens\":50},\"messages\":[{\"role\":\"user\",\"content\":[{\"text\":\"hi\"}]}],\"system\":[{\"text\":\"stable\"}]}",
      ))
      |> or_fail_with(
        "Expected the operation to omit checkpoints on stable instructions when caching is off",
      )
    }),
    it("preserve tool success and keep observations before user text", fn() {
      // Act
      let actual = capture(tool_input(Succeeded, [ResultText("news")]))

      // Assert
      actual
      |> should
      |> be_equal(sent(
        "{\"inferenceConfig\":{\"maxTokens\":50},\"messages\":[{\"role\":\"user\",\"content\":[{\"text\":\"hi\"}]},{\"role\":\"assistant\",\"content\":[{\"text\":\"checking\"},{\"toolUse\":{\"toolUseId\":\"call\",\"name\":\"lookup\",\"input\":{}}}]},{\"role\":\"user\",\"content\":[{\"toolResult\":{\"toolUseId\":\"call\",\"content\":[{\"text\":\"news\"}],\"status\":\"success\"}},{\"text\":\"next\"}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to preserve tool success and keep observations before user text",
      )
    }),
    it("preserve tool failure and keep observations before user text", fn() {
      // Act
      let actual = capture(tool_input(Failed, [ResultText("news")]))

      // Assert
      actual
      |> should
      |> be_equal(sent(
        "{\"inferenceConfig\":{\"maxTokens\":50},\"messages\":[{\"role\":\"user\",\"content\":[{\"text\":\"hi\"}]},{\"role\":\"assistant\",\"content\":[{\"text\":\"checking\"},{\"toolUse\":{\"toolUseId\":\"call\",\"name\":\"lookup\",\"input\":{}}}]},{\"role\":\"user\",\"content\":[{\"toolResult\":{\"toolUseId\":\"call\",\"content\":[{\"text\":\"news\"}],\"status\":\"error\"}},{\"text\":\"next\"}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to preserve tool failure and keep observations before user text",
      )
    }),
    it("preserve tool denial and keep observations before user text", fn() {
      // Act
      let actual =
        capture(tool_input(Denied("private", "hidden"), [ResultText("news")]))

      // Assert
      actual
      |> should
      |> be_equal(sent(
        "{\"inferenceConfig\":{\"maxTokens\":50},\"messages\":[{\"role\":\"user\",\"content\":[{\"text\":\"hi\"}]},{\"role\":\"assistant\",\"content\":[{\"text\":\"checking\"},{\"toolUse\":{\"toolUseId\":\"call\",\"name\":\"lookup\",\"input\":{}}}]},{\"role\":\"user\",\"content\":[{\"toolResult\":{\"toolUseId\":\"call\",\"content\":[{\"text\":\"Tool call denied.\"},{\"text\":\"news\"}],\"status\":\"error\"}},{\"text\":\"next\"}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to preserve tool denial and keep observations before user text",
      )
    }),
    it(
      "preserve tool cancellation and keep observations before user text",
      fn() {
        // Act
        let actual =
          capture(
            tool_input(Cancelled("private", "hidden"), [ResultText("news")]),
          )

        // Assert
        actual
        |> should
        |> be_equal(sent(
          "{\"inferenceConfig\":{\"maxTokens\":50},\"messages\":[{\"role\":\"user\",\"content\":[{\"text\":\"hi\"}]},{\"role\":\"assistant\",\"content\":[{\"text\":\"checking\"},{\"toolUse\":{\"toolUseId\":\"call\",\"name\":\"lookup\",\"input\":{}}}]},{\"role\":\"user\",\"content\":[{\"toolResult\":{\"toolUseId\":\"call\",\"content\":[{\"text\":\"Tool call cancelled.\"},{\"text\":\"news\"}],\"status\":\"error\"}},{\"text\":\"next\"}]}]}",
        ))
        |> or_fail_with(
          "Expected the operation to preserve tool cancellation and keep observations before user text",
        )
      },
    ),
    it("preserve tool uncertainty and keep observations before user text", fn() {
      // Act
      let actual = capture(tool_input(OutcomeUnknown, [ResultText("news")]))

      // Assert
      actual
      |> should
      |> be_equal(sent(
        "{\"inferenceConfig\":{\"maxTokens\":50},\"messages\":[{\"role\":\"user\",\"content\":[{\"text\":\"hi\"}]},{\"role\":\"assistant\",\"content\":[{\"text\":\"checking\"},{\"toolUse\":{\"toolUseId\":\"call\",\"name\":\"lookup\",\"input\":{}}}]},{\"role\":\"user\",\"content\":[{\"toolResult\":{\"toolUseId\":\"call\",\"content\":[{\"text\":\"Outcome unknown. The action may have taken effect.\"},{\"text\":\"news\"}],\"status\":\"error\"}},{\"text\":\"next\"}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to preserve tool uncertainty and keep observations before user text",
      )
    }),
    it(
      "reject a completed exchange without tool declarations on a text-only model before dispatch",
      fn() {
        // Arrange
        let request = tool_input(Succeeded, [ResultText("news")])

        // Act
        let actual =
          observe(request, Profile(..profile(), tools: WithoutTools), "aws", [])

        // Assert
        actual
        |> should
        |> be_equal(#(failure(InvalidRequest(UnsupportedTools)), []))
        |> or_fail_with(
          "Expected the operation to reject a completed exchange without tool declarations on a text-only model before dispatch",
        )
      },
    ),
    it("reject an observation on a text-only model before dispatch", fn() {
      // Arrange
      let request =
        ModelRequest(..input(), messages: [
          ToolResultMessage([ToolResult("call", "lookup", [], Succeeded)]),
        ])

      // Act
      let actual =
        observe(request, Profile(..profile(), tools: WithoutTools), "aws", [])

      // Assert
      actual
      |> should
      |> be_equal(#(failure(InvalidRequest(UnsupportedTools)), []))
      |> or_fail_with(
        "Expected the operation to reject an observation on a text-only model before dispatch",
      )
    }),
    it(
      "reject a prior tool after text when tools are disabled before dispatch",
      fn() {
        // Arrange
        let request =
          ModelRequest(..input(), messages: [
            AssistantMessage([
              AssistantText("start"),
              ToolUse("call", "lookup", object([])),
            ]),
          ])

        // Act
        let actual =
          observe(request, Profile(..profile(), tools: WithoutTools), "aws", [])

        // Assert
        actual
        |> should
        |> be_equal(#(failure(InvalidRequest(UnsupportedTools)), []))
        |> or_fail_with(
          "Expected the operation to reject a prior tool after text when tools are disabled before dispatch",
        )
      },
    ),
    it("decline unsupported effort before dispatch", fn() {
      // Arrange
      let request = ModelRequest(..input(), effort: MaximumEffort)

      // Act
      let actual = observe(request, profile(), "aws", [])

      // Assert
      actual
      |> should
      |> be_equal(#(failure(InvalidRequest(UnsupportedEffort)), []))
      |> or_fail_with(
        "Expected the operation to decline unsupported effort before dispatch",
      )
    }),
    it("reject tools on a text-only model before dispatch", fn() {
      // Arrange
      let request =
        ModelRequest(..input(), tools: [ToolDefinition("a", "b", object([]))])

      // Act
      let actual =
        observe(request, Profile(..profile(), tools: WithoutTools), "aws", [])

      // Assert
      actual
      |> should
      |> be_equal(#(failure(InvalidRequest(UnsupportedTools)), []))
      |> or_fail_with(
        "Expected the operation to reject tools on a text-only model before dispatch",
      )
    }),
    it("reject strict tools on an ordinary model before dispatch", fn() {
      // Arrange
      let request =
        ModelRequest(..input(), tools: [
          StrictToolDefinition("a", "b", object([])),
        ])

      // Act
      let actual =
        observe(request, Profile(..profile(), tools: OrdinaryTools), "aws", [])

      // Assert
      actual
      |> should
      |> be_equal(#(failure(InvalidRequest(UnsupportedTools)), []))
      |> or_fail_with(
        "Expected the operation to reject strict tools on an ordinary model before dispatch",
      )
    }),
    it("require structured output support before dispatch", fn() {
      // Arrange
      let request = ModelRequest(..input(), output: Some(object([])))

      // Act
      let actual =
        observe(
          request,
          Profile(..profile(), structured_output: False),
          "aws",
          [],
        )

      // Assert
      actual
      |> should
      |> be_equal(#(failure(InvalidRequest(UnsupportedOutput)), []))
      |> or_fail_with(
        "Expected the operation to require structured output support before dispatch",
      )
    }),
    it("reject incompatible short cache intent before dispatch", fn() {
      // Arrange
      let request = ModelRequest(..input(), cache: ShortCache)

      // Act
      let actual =
        observe(request, Profile(..profile(), checkpoints: False), "aws", [])

      // Assert
      actual
      |> should
      |> be_equal(#(failure(InvalidRequest(UnsupportedCache)), []))
      |> or_fail_with(
        "Expected the operation to reject incompatible short cache intent before dispatch",
      )
    }),
    it("reject incompatible long cache intent before dispatch", fn() {
      // Arrange
      let request = ModelRequest(..input(), cache: LongCache)

      // Act
      let actual =
        observe(request, Profile(..profile(), checkpoints: False), "aws", [])

      // Assert
      actual
      |> should
      |> be_equal(#(failure(InvalidRequest(UnsupportedCache)), []))
      |> or_fail_with(
        "Expected the operation to reject incompatible long cache intent before dispatch",
      )
    }),
    it("reject remote context management before dispatch", fn() {
      // Arrange
      let request = ModelRequest(..input(), context: ServerContext(True, True))

      // Act
      let actual = observe(request, profile(), "aws", [])

      // Assert
      actual
      |> should
      |> be_equal(#(failure(InvalidRequest(UnsupportedContext)), []))
      |> or_fail_with(
        "Expected the operation to reject remote context management before dispatch",
      )
    }),
    it("reject model options without a mapping before dispatch", fn() {
      // Arrange
      let request =
        ModelRequest(
          ..input(),
          model: Model(
            "bedrock",
            "regional:1",
            ModelOptions([#("other", string("x"))]),
          ),
        )

      // Act
      let actual = observe(request, profile(), "aws", [])

      // Assert
      actual
      |> should
      |> be_equal(#(failure(InvalidRequest(UnsupportedModelOptions)), []))
      |> or_fail_with(
        "Expected the operation to reject model options without a mapping before dispatch",
      )
    }),
    it("reject held state before dispatch", fn() {
      // Arrange
      let request =
        ModelRequest(
          ..input(),
          state: Some(ProviderState("bedrock", "private", "id", [])),
        )

      // Act
      let actual = observe(request, profile(), "aws", [])

      // Assert
      actual
      |> should
      |> be_equal(#(failure(StateMismatch), []))
      |> or_fail_with(
        "Expected the operation to reject held state before dispatch",
      )
    }),
    it("decline unsupported images before dispatch", fn() {
      // Arrange
      let request =
        ModelRequest(..input(), messages: [
          UserMessage([UserImage("image/png", <<>>)]),
        ])

      // Act
      let actual = observe(request, profile(), "aws", [])

      // Assert
      actual
      |> should
      |> be_equal(#(failure(InvalidRequest(UnsupportedImage)), []))
      |> or_fail_with(
        "Expected the operation to decline unsupported images before dispatch",
      )
    }),
    it("decline unsupported documents before dispatch", fn() {
      // Arrange
      let request =
        ModelRequest(..input(), messages: [
          UserMessage([UserDocument("application/pdf", "name", <<>>)]),
        ])

      // Act
      let actual = observe(request, profile(), "aws", [])

      // Assert
      actual
      |> should
      |> be_equal(#(failure(InvalidRequest(UnsupportedDocument)), []))
      |> or_fail_with(
        "Expected the operation to decline unsupported documents before dispatch",
      )
    }),
    it("reject private reasoning replay before dispatch", fn() {
      // Arrange
      let request =
        ModelRequest(..input(), messages: [
          AssistantMessage([
            Reasoning(
              "private",
              create_provider_data(
                provider: "bedrock",
                kind: "thinking",
                payload: string("x"),
              ),
            ),
          ]),
        ])

      // Act
      let actual = observe(request, profile(), "aws", [])

      // Assert
      actual
      |> should
      |> be_equal(#(failure(InvalidRequest(UnsupportedReasoning)), []))
      |> or_fail_with(
        "Expected the operation to reject private reasoning replay before dispatch",
      )
    }),
    it("reject opaque provider items before dispatch", fn() {
      // Arrange
      let request =
        ModelRequest(..input(), messages: [
          AssistantMessage([
            ProviderItem(create_provider_data(
              provider: "bedrock",
              kind: "other",
              payload: string("x"),
            )),
          ]),
        ])

      // Act
      let actual = observe(request, profile(), "aws", [])

      // Assert
      actual
      |> should
      |> be_equal(#(failure(InvalidRequest(UnsupportedProviderItem)), []))
      |> or_fail_with(
        "Expected the operation to reject opaque provider items before dispatch",
      )
    }),
    it("reject an unmatched tool call before dispatch", fn() {
      // Arrange
      let request =
        ModelRequest(..input(), messages: [
          AssistantMessage([ToolUse("id", "name", object([]))]),
        ])

      // Act
      let actual = observe(request, profile(), "aws", [])

      // Assert
      actual
      |> should
      |> be_equal(#(failure(InvalidRequest(InvalidToolCorrelation)), []))
      |> or_fail_with(
        "Expected the operation to reject an unmatched tool call before dispatch",
      )
    }),
    it("decline image observations before dispatch", fn() {
      // Arrange
      let request = tool_input(Succeeded, [ResultImage("image/png", <<>>)])

      // Act
      let actual = observe(request, profile(), "aws", [])

      // Assert
      actual
      |> should
      |> be_equal(#(failure(InvalidRequest(UnsupportedImage)), []))
      |> or_fail_with(
        "Expected the operation to decline image observations before dispatch",
      )
    }),
    it("decline document observations before dispatch", fn() {
      // Arrange
      let request =
        tool_input(Succeeded, [ResultDocument("application/pdf", "name", <<>>)])

      // Act
      let actual = observe(request, profile(), "aws", [])

      // Assert
      actual
      |> should
      |> be_equal(#(failure(InvalidRequest(UnsupportedDocument)), []))
      |> or_fail_with(
        "Expected the operation to decline document observations before dispatch",
      )
    }),
    it("permit plain assistant history when tools are disabled", fn() {
      // Arrange
      let request =
        ModelRequest(..input(), messages: [
          AssistantMessage([AssistantText("history")]),
          UserMessage([UserText("hi")]),
        ])

      // Act
      let actual =
        observe(request, Profile(..profile(), tools: WithoutTools), "aws", []).1

      // Assert
      actual
      |> should
      |> be_equal(sent(
        "{\"inferenceConfig\":{\"maxTokens\":50},\"messages\":[{\"role\":\"assistant\",\"content\":[{\"text\":\"history\"}]},{\"role\":\"user\",\"content\":[{\"text\":\"hi\"}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to permit plain assistant history when tools are disabled",
      )
    }),
    it("retain usage for end_turn", fn() {
      // Arrange
      let chunks = [message_start(), turn_stop(), usage()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(standard(EndOfTurn))
      |> or_fail_with("Expected the operation to retain usage for end_turn")
    }),
    it("retain usage for stop_sequence", fn() {
      // Arrange
      let chunks = [message_start(), sequence_stop(), usage()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(standard(StopSequenceReached))
      |> or_fail_with(
        "Expected the operation to retain usage for stop_sequence",
      )
    }),
    it("retain usage for max_tokens", fn() {
      // Arrange
      let chunks = [message_start(), token_stop(), usage()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(standard(OutputTokensReached))
      |> or_fail_with("Expected the operation to retain usage for max_tokens")
    }),
    it("retain usage for model_context_window_exceeded", fn() {
      // Arrange
      let chunks = [message_start(), context_stop(), usage()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(standard(ContextFull))
      |> or_fail_with(
        "Expected the operation to retain usage for model_context_window_exceeded",
      )
    }),
    it("retain usage for content_filtered", fn() {
      // Arrange
      let chunks = [message_start(), filter_stop(), usage()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(standard(ResponseIncomplete(Some("content_filtered"))))
      |> or_fail_with(
        "Expected the operation to retain usage for content_filtered",
      )
    }),
    it("retain usage for guardrail_intervened", fn() {
      // Arrange
      let chunks = [message_start(), guardrail_stop(), usage()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(standard(ResponseIncomplete(Some("guardrail_intervened"))))
      |> or_fail_with(
        "Expected the operation to retain usage for guardrail_intervened",
      )
    }),
    it("retain usage for malformed_tool_use", fn() {
      // Arrange
      let chunks = [message_start(), malformed_tool_stop(), usage()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(standard(ResponseIncomplete(Some("malformed_tool_use"))))
      |> or_fail_with(
        "Expected the operation to retain usage for malformed_tool_use",
      )
    }),
    it("retain usage for malformed_model_output", fn() {
      // Arrange
      let chunks = [message_start(), malformed_output_stop(), usage()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(standard(ResponseIncomplete(Some("malformed_model_output"))))
      |> or_fail_with(
        "Expected the operation to retain usage for malformed_model_output",
      )
    }),
    it(
      "assemble private text in order and keep separate read and write charges",
      fn() {
        // Arrange
        let chunks = [
          message_start(),
          greeting(),
          punctuation(),
          block_stop(),
          turn_stop(),
          cache_usage(),
        ]

        // Act
        let actual = read(chunks)

        // Assert
        actual
        |> should
        |> be_equal(
          receipt(ModelResponse(
            "aws",
            [AssistantText("hi!")],
            EndOfTurn,
            Usage(5, 4, 3, 2, 1, 0),
            None,
            None,
          )),
        )
        |> or_fail_with(
          "Expected the operation to assemble private text in order and keep separate read and write charges",
        )
      },
    ),
    it("assemble typed tools only after stop and metadata", fn() {
      // Arrange
      let chunks = [
        message_start(),
        tool_start(),
        argument_start(),
        argument_end(),
        block_stop(),
        tool_stop(),
        usage(),
      ]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(
        receipt(ModelResponse(
          "aws",
          [ToolUse("call", "lookup", object([#("unit", string("K"))]))],
          ToolUseRequested,
          Usage(5, 4, 0, 0, 1, 1),
          None,
          None,
        )),
      )
      |> or_fail_with(
        "Expected the operation to assemble typed tools only after stop and metadata",
      )
    }),
    it(
      "suppress an interrupted call without parsing its unfinished arguments",
      fn() {
        // Arrange
        let chunks = [
          message_start(),
          tool_start(),
          open_brace(),
          block_stop(),
          token_stop(),
          usage(),
        ]

        // Act
        let actual = read(chunks)

        // Assert
        actual
        |> should
        |> be_equal(standard(OutputTokensReached))
        |> or_fail_with(
          "Expected the operation to suppress an interrupted call without parsing its unfinished arguments",
        )
      },
    ),
    it("refuse the wrong sender", fn() {
      // Arrange
      let chunks = [wrong_sender()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(ResponseUnreadable("Unexpected Converse event")))
      |> or_fail_with("Expected the operation to refuse the wrong sender")
    }),
    it("refuse a duplicate start", fn() {
      // Arrange
      let chunks = [message_start(), message_start()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(ResponseUnreadable("Unexpected Converse event")))
      |> or_fail_with("Expected the operation to refuse a duplicate start")
    }),
    it("refuse a skipped part", fn() {
      // Arrange
      let chunks = [message_start(), skipped_delta()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(ResponseUnreadable("Unexpected Converse event")))
      |> or_fail_with("Expected the operation to refuse a skipped part")
    }),
    it("reject the wrong ending index", fn() {
      // Arrange
      let chunks = [message_start(), greeting(), skipped_close()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(ResponseUnreadable("Unexpected Converse event")))
      |> or_fail_with("Expected the operation to reject the wrong ending index")
    }),
    it("reject a stop in an unfinished block", fn() {
      // Arrange
      let chunks = [message_start(), tool_start(), turn_stop()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(ResponseUnreadable("Unexpected Converse event")))
      |> or_fail_with(
        "Expected the operation to reject a stop in an unfinished block",
      )
    }),
    it("reject metadata before a stop", fn() {
      // Arrange
      let chunks = [message_start(), usage()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(ResponseUnreadable("Unexpected Converse event")))
      |> or_fail_with("Expected the operation to reject metadata before a stop")
    }),
    it("reject arguments without a tool start", fn() {
      // Arrange
      let chunks = [message_start(), empty_object()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(ResponseUnreadable("Unexpected Converse event")))
      |> or_fail_with(
        "Expected the operation to reject arguments without a tool start",
      )
    }),
    it("reject text during a tool", fn() {
      // Arrange
      let chunks = [message_start(), tool_start(), greeting()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(ResponseUnreadable("Unexpected Converse event")))
      |> or_fail_with("Expected the operation to reject text during a tool")
    }),
    it("reject two stops", fn() {
      // Arrange
      let chunks = [message_start(), turn_stop(), turn_stop()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(ResponseUnreadable("Unexpected Converse event")))
      |> or_fail_with("Expected the operation to reject two stops")
    }),
    it("reject a stop without billing metadata", fn() {
      // Arrange
      let chunks = [message_start(), turn_stop()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(StreamBroken("Missing terminal event")))
      |> or_fail_with(
        "Expected the operation to reject a stop without billing metadata",
      )
    }),
    it("reject a second metadata event", fn() {
      // Arrange
      let chunks = [message_start(), turn_stop(), usage(), usage()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(ResponseUnreadable("Data after terminal event")))
      |> or_fail_with(
        "Expected the operation to reject a second metadata event",
      )
    }),
    it("reject an unknown event", fn() {
      // Arrange
      let chunks = [unknown_event()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(ResponseUnreadable("Unsupported Converse event")))
      |> or_fail_with("Expected the operation to reject an unknown event")
    }),
    it("reject an unknown stop", fn() {
      // Arrange
      let chunks = [message_start(), unknown_stop()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(ResponseUnreadable("Unknown Converse stop reason")))
      |> or_fail_with("Expected the operation to reject an unknown stop")
    }),
    it("reject an ambiguous start", fn() {
      // Arrange
      let chunks = [message_start(), empty_start()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(
        failure(
          InvalidProviderData(
            UnableToDecode([DecodeError("one client tool start", "Dict", [])]),
          ),
        ),
      )
      |> or_fail_with("Expected the operation to reject an ambiguous start")
    }),
    it("reject a server tool before sending any argument delta", fn() {
      // Arrange
      let chunks = [message_start(), server_tool()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(
        failure(
          InvalidProviderData(
            UnableToDecode([
              DecodeError("named client tool", "Dict", ["start", "toolUse"]),
            ]),
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject a server tool before sending any argument delta",
      )
    }),
    it("reject a delta with multiple members", fn() {
      // Arrange
      let chunks = [message_start(), ambiguous_delta()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(
        failure(
          InvalidProviderData(
            UnableToDecode([
              DecodeError("one text or client tool delta", "Dict", []),
            ]),
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject a delta with multiple members",
      )
    }),
    it("reject repeated call identifiers on different blocks", fn() {
      // Arrange
      let chunks = [
        message_start(),
        tool_start(),
        empty_object(),
        block_stop(),
        repeated_call(),
        repeated_input(),
        skipped_close(),
        tool_stop(),
        usage(),
      ]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(ResponseUnreadable("Missing or ambiguous tool call")))
      |> or_fail_with(
        "Expected the operation to reject repeated call identifiers on different blocks",
      )
    }),
    it("reject late text after a stop", fn() {
      // Arrange
      let chunks = [message_start(), turn_stop(), late_text()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(ResponseUnreadable("Unexpected Converse event")))
      |> or_fail_with("Expected the operation to reject late text after a stop")
    }),
    it("require the provider output count before reporting usage", fn() {
      // Arrange
      let chunks = [message_start(), turn_stop(), missing_output_tokens()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(
        failure(
          InvalidProviderData(
            UnableToDecode([
              DecodeError("Field", "Nothing", ["usage", "outputTokens"]),
            ]),
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to require the provider output count before reporting usage",
      )
    }),
    it("reject a tool stop without a proposal", fn() {
      // Arrange
      let chunks = [message_start(), tool_stop(), usage()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(ResponseUnreadable("Missing or ambiguous tool call")))
      |> or_fail_with(
        "Expected the operation to reject a tool stop without a proposal",
      )
    }),
    it("reject an unconfirmed proposal on a normal stop", fn() {
      // Arrange
      let chunks = [
        message_start(),
        tool_start(),
        empty_object(),
        block_stop(),
        turn_stop(),
        usage(),
      ]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(
        failure(ResponseUnreadable("Incomplete turn or missing tool stop")),
      )
      |> or_fail_with(
        "Expected the operation to reject an unconfirmed proposal on a normal stop",
      )
    }),
    it("reject a corrupt tool argument on a tool stop", fn() {
      // Arrange
      let chunks = [
        message_start(),
        tool_start(),
        open_brace(),
        block_stop(),
        tool_stop(),
        usage(),
      ]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(InvalidProviderData(UnexpectedEndOfInput)))
      |> or_fail_with(
        "Expected the operation to reject a corrupt tool argument on a tool stop",
      )
    }),
    it("preserve an exception after usage", fn() {
      // Arrange
      let chunks = [message_start(), turn_stop(), usage(), throttled()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(StreamRejected("throttlingException", "busy")))
      |> or_fail_with(
        "Expected the operation to preserve an exception after usage",
      )
    }),
    it("reject invalid event JSON", fn() {
      // Arrange
      let chunks = [partial_json()]

      // Act
      let actual = read(chunks)

      // Assert
      actual
      |> should
      |> be_equal(failure(InvalidProviderData(UnexpectedEndOfInput)))
      |> or_fail_with("Expected the operation to reject invalid event JSON")
    }),
    it("use Claude only when selected by the model profile", fn() {
      // Arrange
      let selected = Profile(..profile(), format: ClaudeMessages)
      let data =
        fixture(
          "AAABDwAAAEvNIAMFDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6ImV5SjBlWEJsSWpvaWJXVnpjMkZuWlY5emRHRnlkQ0lzSW0xbGMzTmhaMlVpT25zaWNtOXNaU0k2SW1GemMybHpkR0Z1ZENJc0ltTnZiblJsYm5RaU9sdGRMQ0pwWkNJNkltMXpaeUlzSW5WellXZGxJanA3SW1sdWNIVjBYM1J2YTJWdWN5STZOU3dpYjNWMGNIVjBYM1J2YTJWdWN5STZNSDE5ZlE9PSJ9VmLObAAAANsAAABLegkJOQ06bWVzc2FnZS10eXBlBwAFZXZlbnQLOmV2ZW50LXR5cGUHAAVjaHVuaw06Y29udGVudC10eXBlBwAQYXBwbGljYXRpb24vanNvbnsiYnl0ZXMiOiJleUowZVhCbElqb2liV1Z6YzJGblpWOWtaV3gwWVNJc0ltUmxiSFJoSWpwN0luTjBiM0JmY21WaGMyOXVJam9pWlc1a1gzUjFjbTRpZlN3aWRYTmhaMlVpT25zaWIzVjBjSFYwWDNSdmEyVnVjeUk2TkgxOSJ97A1pNgAAAIcAAABLh+or8w06bWVzc2FnZS10eXBlBwAFZXZlbnQLOmV2ZW50LXR5cGUHAAVjaHVuaw06Y29udGVudC10eXBlBwAQYXBwbGljYXRpb24vanNvbnsiYnl0ZXMiOiJleUowZVhCbElqb2liV1Z6YzJGblpWOXpkRzl3SW4wPSJ9WKTdLg==",
        )

      // Act
      let actual = observe(input(), selected, "aws", [fragment(data)])

      // Assert
      actual
      |> should
      |> be_equal(
        #(
          receipt(ModelResponse(
            "msg",
            [],
            EndOfTurn,
            Usage(5, 4, 0, 0, 1, 0),
            None,
            None,
          )),
          [
            Sent(
              "/model/regional%3A1/invoke-with-response-stream",
              from_string(
                "{\"anthropic_version\":\"bedrock-2023-05-31\",\"max_tokens\":50,\"output_config\":{\"effort\":\"medium\"},\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"hi\"}]}]}",
              ),
            ),
            Closed,
          ],
        ),
      )
      |> or_fail_with(
        "Expected the operation to use Claude only when selected by the model profile",
      )
    }),
  ])
}

fn fixture(encoded: String) -> BitArray {
  let assert Ok(data) = base64_decode(encoded)
  data
}

fn input() -> ModelRequest {
  ModelRequest(
    "ref",
    create_bedrock_model("regional:1"),
    [],
    [],
    [UserMessage([UserText("hi")])],
    None,
    MediumEffort,
    50,
    NoCache,
    ServerContext(False, False),
    None,
    "private",
  )
}

fn fields(effort: Effort) -> Result(List(#(String, Json)), RequestFault) {
  case effort {
    MaximumEffort -> Error(UnsupportedEffort)
    HighEffort -> Ok([#("effort", string("high"))])
    _ -> Ok([])
  }
}

fn profile() -> Profile {
  Profile(ConverseMessages(fields), 1000, StrictTools, True, True)
}

fn runtime(
  selected: Profile,
  id: String,
  chunks: List(Fragment),
  audit: Subject(Action),
) -> Runtime {
  let assert Ok(time) = parse_rfc3339("2025-02-03T04:05:06.567Z")
  let data = new_subject()
  each(chunks, fn(chunk) { send(data, chunk) })
  send(data, Ok(None))
  Runtime(
    "runtime.example",
    "us-east-1",
    fn() { time },
    fn() {
      Some(create_credentials(
        access_key_id: "fixture",
        secret_access_key: "example",
      ))
    },
    fn(_) { selected },
    fn(record, _, body) {
      send(audit, Sent(record.path, body))
      Ok(
        ResponseBody(id, fn() { receive_forever(data) }, fn() {
          send(audit, Closed)
        }),
      )
    },
  )
}

fn observe(
  request: ModelRequest,
  selected: Profile,
  id: String,
  chunks: List(Fragment),
) -> #(Reply, List(Action)) {
  let audit = new_subject()
  let instance = runtime(selected, id, chunks, audit)
  let response = bedrock_provider(request, instance, new_subject())
  send(audit, End)
  #(response, actions(audit, []))
}

fn actions(audit: Subject(Action), previous: List(Action)) -> List(Action) {
  case receive_forever(audit) {
    End -> reverse(previous)
    action -> actions(audit, [action, ..previous])
  }
}

fn read(chunks: List(BitArray)) -> Reply {
  observe(input(), profile(), "aws", map(chunks, fragment)).0
}

fn fragment(bytes: BitArray) -> Fragment {
  Ok(Some(bytes))
}

fn failure(reason: ProviderFailure) -> Reply {
  Error(
    agent_error_to_dream_error(AgentError(
      None,
      None,
      ProviderFailed("ref", reason),
    )),
  )
}

fn receipt(response: ModelResponse) -> Reply {
  Ok(ModelReceipt("ref", "bedrock", "regional:1", response))
}

fn standard(reason: StopReason) -> Reply {
  receipt(ModelResponse("aws", [], reason, Usage(5, 4, 0, 0, 1, 0), None, None))
}

fn tool_input(outcome: ToolOutcome, parts: List(ResultPart)) -> ModelRequest {
  ModelRequest(..input(), messages: [
    UserMessage([UserText("hi")]),
    AssistantMessage([
      AssistantText("checking"),
      ToolUse("call", "lookup", object([])),
    ]),
    ToolResultMessage([ToolResult("call", "lookup", parts, outcome)]),
    UserMessage([UserText("next")]),
  ])
}

fn capture(request: ModelRequest) -> List(Action) {
  observe(request, profile(), "aws", []).1
}

fn sent(body: String) -> List(Action) {
  [Sent("/model/regional%3A1/converse-stream", from_string(body)), Closed]
}

fn message_start() -> BitArray {
  fixture(
    "AAAAdgAAAFKW1freDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcADG1lc3NhZ2VTdGFydA06Y29udGVudC10eXBlBwAQYXBwbGljYXRpb24vanNvbnsicm9sZSI6ImFzc2lzdGFudCJ9HMa+GA==",
  )
}

fn tool_start() -> BitArray {
  fixture(
    "AAAAtwAAAFcyys86DTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAEWNvbnRlbnRCbG9ja1N0YXJ0DTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJjb250ZW50QmxvY2tJbmRleCI6MCwic3RhcnQiOnsidG9vbFVzZSI6eyJ0b29sVXNlSWQiOiJjYWxsIiwibmFtZSI6Imxvb2t1cCJ9fX2CXhw/",
  )
}

fn block_stop() -> BitArray {
  fixture(
    "AAAAfQAAAFbmaA/WDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAEGNvbnRlbnRCbG9ja1N0b3ANOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImNvbnRlbnRCbG9ja0luZGV4IjowfVh+qsI=",
  )
}

fn turn_stop() -> BitArray {
  fixture(
    "AAAAegAAAFHKLEZlDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAC21lc3NhZ2VTdG9wDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJzdG9wUmVhc29uIjoiZW5kX3R1cm4ifT3DO/o=",
  )
}

fn usage() -> BitArray {
  fixture(
    "AAAAtAAAAE4RAR0qDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcACG1ldGFkYXRhDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJ1c2FnZSI6eyJpbnB1dFRva2VucyI6NSwib3V0cHV0VG9rZW5zIjo0LCJ0b3RhbFRva2VucyI6OX0sIm1ldHJpY3MiOnsibGF0ZW5jeU1zIjoyfX1nrIWa",
  )
}

fn tool_stop() -> BitArray {
  fixture(
    "AAAAegAAAFHKLEZlDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAC21lc3NhZ2VTdG9wDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJzdG9wUmVhc29uIjoidG9vbF91c2Uiff+3G4c=",
  )
}

fn greeting() -> BitArray {
  fixture(
    "AAAAlAAAAFe0q5ruDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAEWNvbnRlbnRCbG9ja0RlbHRhDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJjb250ZW50QmxvY2tJbmRleCI6MCwiZGVsdGEiOnsidGV4dCI6ImhpIn19nHC9Rg==",
  )
}

fn empty_object() -> BitArray {
  fixture(
    "AAAAoQAAAFfdaq0YDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAEWNvbnRlbnRCbG9ja0RlbHRhDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJjb250ZW50QmxvY2tJbmRleCI6MCwiZGVsdGEiOnsidG9vbFVzZSI6eyJpbnB1dCI6Int9In19fWyrmDs=",
  )
}

fn repeated_call() -> BitArray {
  fixture(
    "AAAAtwAAAFcyys86DTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAEWNvbnRlbnRCbG9ja1N0YXJ0DTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJjb250ZW50QmxvY2tJbmRleCI6MSwic3RhcnQiOnsidG9vbFVzZSI6eyJ0b29sVXNlSWQiOiJjYWxsIiwibmFtZSI6Imxvb2t1cCJ9fX3rEhnO",
  )
}

fn repeated_input() -> BitArray {
  fixture(
    "AAAAoQAAAFfdaq0YDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAEWNvbnRlbnRCbG9ja0RlbHRhDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJjb250ZW50QmxvY2tJbmRleCI6MSwiZGVsdGEiOnsidG9vbFVzZSI6eyJpbnB1dCI6Int9In19fexbjyQ=",
  )
}

fn missing_output_tokens() -> BitArray {
  fixture(
    "AAAAiQAAAE5IsGEdDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcACG1ldGFkYXRhDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJ1c2FnZSI6eyJpbnB1dFRva2VucyI6NSwidG90YWxUb2tlbnMiOjl9fb3SorM=",
  )
}

fn late_text() -> BitArray {
  fixture(
    "AAAAlwAAAFfzC+A+DTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAEWNvbnRlbnRCbG9ja0RlbHRhDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJjb250ZW50QmxvY2tJbmRleCI6MCwiZGVsdGEiOnsidGV4dCI6ImFmdGVyIn19ROiDkQ==",
  )
}

fn sequence_stop() -> BitArray {
  fixture(
    "AAAAfwAAAFECzMkVDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAC21lc3NhZ2VTdG9wDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJzdG9wUmVhc29uIjoic3RvcF9zZXF1ZW5jZSJ9m/rdew==",
  )
}

fn token_stop() -> BitArray {
  fixture(
    "AAAAfAAAAFFFbLPFDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAC21lc3NhZ2VTdG9wDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJzdG9wUmVhc29uIjoibWF4X3Rva2VucyJ9g1OFTA==",
  )
}

fn context_stop() -> BitArray {
  fixture(
    "AAAAjwAAAFFK+JlIDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAC21lc3NhZ2VTdG9wDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJzdG9wUmVhc29uIjoibW9kZWxfY29udGV4dF93aW5kb3dfZXhjZWVkZWQifTc1Ukc=",
  )
}

fn filter_stop() -> BitArray {
  fixture(
    "AAAAggAAAFGyaF35DTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAC21lc3NhZ2VTdG9wDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJzdG9wUmVhc29uIjoiY29udGVudF9maWx0ZXJlZCJ9pZ3TTQ==",
  )
}

fn guardrail_stop() -> BitArray {
  fixture(
    "AAAAhgAAAFFH6Ps5DTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAC21lc3NhZ2VTdG9wDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJzdG9wUmVhc29uIjoiZ3VhcmRyYWlsX2ludGVydmVuZWQifVYf5Yc=",
  )
}

fn malformed_tool_stop() -> BitArray {
  fixture(
    "AAAAhAAAAFE9KKhZDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAC21lc3NhZ2VTdG9wDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJzdG9wUmVhc29uIjoibWFsZm9ybWVkX3Rvb2xfdXNlIn3VvkIY",
  )
}

fn malformed_output_stop() -> BitArray {
  fixture(
    "AAAAiAAAAFH42EVYDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAC21lc3NhZ2VTdG9wDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJzdG9wUmVhc29uIjoibWFsZm9ybWVkX21vZGVsX291dHB1dCJ9JcqEqQ==",
  )
}

fn punctuation() -> BitArray {
  fixture(
    "AAAAkwAAAFcGi0b+DTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAEWNvbnRlbnRCbG9ja0RlbHRhDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJjb250ZW50QmxvY2tJbmRleCI6MCwiZGVsdGEiOnsidGV4dCI6IiEifX0fQa+T",
  )
}

fn cache_usage() -> BitArray {
  fixture(
    "AAAA5wAAAE5usqgxDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcACG1ldGFkYXRhDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJ1c2FnZSI6eyJpbnB1dFRva2VucyI6NSwib3V0cHV0VG9rZW5zIjo0LCJ0b3RhbFRva2VucyI6OSwiY2FjaGVSZWFkSW5wdXRUb2tlbnMiOjIsImNhY2hlV3JpdGVJbnB1dFRva2VucyI6M30sIm1ldHJpY3MiOnsibGF0ZW5jeU1zIjoyfX0bE6pp",
  )
}

fn argument_start() -> BitArray {
  fixture(
    "AAAAqQAAAFftGubZDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAEWNvbnRlbnRCbG9ja0RlbHRhDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJjb250ZW50QmxvY2tJbmRleCI6MCwiZGVsdGEiOnsidG9vbFVzZSI6eyJpbnB1dCI6IntcInVuaXRcIjoifX19X7r9jw==",
  )
}

fn argument_end() -> BitArray {
  fixture(
    "AAAApQAAAFco6gvYDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAEWNvbnRlbnRCbG9ja0RlbHRhDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJjb250ZW50QmxvY2tJbmRleCI6MCwiZGVsdGEiOnsidG9vbFVzZSI6eyJpbnB1dCI6IlwiS1wifSJ9fX3C/9MI",
  )
}

fn open_brace() -> BitArray {
  fixture(
    "AAAAoAAAAFfgCoSoDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAEWNvbnRlbnRCbG9ja0RlbHRhDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJjb250ZW50QmxvY2tJbmRleCI6MCwiZGVsdGEiOnsidG9vbFVzZSI6eyJpbnB1dCI6InsifX19XLN0tQ==",
  )
}

fn wrong_sender() -> BitArray {
  fixture(
    "AAAAcQAAAFIk9SbODTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcADG1lc3NhZ2VTdGFydA06Y29udGVudC10eXBlBwAQYXBwbGljYXRpb24vanNvbnsicm9sZSI6InVzZXIifeZ+Drc=",
  )
}

fn skipped_delta() -> BitArray {
  fixture(
    "AAAAlQAAAFeJy7NeDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAEWNvbnRlbnRCbG9ja0RlbHRhDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJjb250ZW50QmxvY2tJbmRleCI6MSwiZGVsdGEiOnsidGV4dCI6Im91dCJ9fUPjKzs=",
  )
}

fn skipped_close() -> BitArray {
  fixture(
    "AAAAfQAAAFbmaA/WDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAEGNvbnRlbnRCbG9ja1N0b3ANOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImNvbnRlbnRCbG9ja0luZGV4IjoxfUFlm4M=",
  )
}

fn unknown_event() -> BitArray {
  fixture(
    "AAAAXwAAAE3XDLpeDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAB3Vua25vd24NOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257fSALBlo=",
  )
}

fn unknown_stop() -> BitArray {
  fixture(
    "AAAAeQAAAFGNjDy1DTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAC21lc3NhZ2VTdG9wDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJzdG9wUmVhc29uIjoidW5rbm93biJ9sIFPew==",
  )
}

fn empty_start() -> BitArray {
  fixture(
    "AAAAiQAAAFcs28ndDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAEWNvbnRlbnRCbG9ja1N0YXJ0DTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJjb250ZW50QmxvY2tJbmRleCI6MCwic3RhcnQiOnt9fRGZXlk=",
  )
}

fn server_tool() -> BitArray {
  fixture(
    "AAAA0AAAAFcZ2GRnDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAEWNvbnRlbnRCbG9ja1N0YXJ0DTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJjb250ZW50QmxvY2tJbmRleCI6MCwic3RhcnQiOnsidG9vbFVzZSI6eyJ0b29sVXNlSWQiOiJjYWxsIiwibmFtZSI6Imxvb2t1cCIsInR5cGUiOiJzZXJ2ZXJfdG9vbF91c2UifX19fVPXOQ==",
  )
}

fn ambiguous_delta() -> BitArray {
  fixture(
    "AAAArQAAAFcYmkAZDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcAEWNvbnRlbnRCbG9ja0RlbHRhDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJjb250ZW50QmxvY2tJbmRleCI6MCwiZGVsdGEiOnsidGV4dCI6ImhpIiwidG9vbFVzZSI6eyJpbnB1dCI6Int9In19fTe/6ok=",
  )
}

fn throttled() -> BitArray {
  fixture(
    "AAAAVAAAAEDebffyDTptZXNzYWdlLXR5cGUHAAlleGNlcHRpb24POmV4Y2VwdGlvbi10eXBlBwATdGhyb3R0bGluZ0V4Y2VwdGlvbmJ1c3k8a9o8",
  )
}

fn partial_json() -> BitArray {
  fixture(
    "AAAAQgAAADEWz9R6DTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcADG1lc3NhZ2VTdGFydHsZZ57L",
  )
}
