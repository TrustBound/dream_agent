//// Verify Responses JSON, provider boundaries and conversation references.

import dream_agent/anthropic_test.{request}
import dream_agent/failure.{
  type ProviderFailure, InvalidRequest, InvalidToolCorrelation,
  MissingImageDetail, PartialByte, ProviderMismatch, StateMismatch,
  UnsupportedCache, UnsupportedContext, UnsupportedModelOptions,
  UnsupportedProviderItem, UnsupportedReasoning,
}
import dream_agent/message.{
  type Message, AssistantMessage, AssistantText, Cancelled, Denied, Failed,
  Notice, OutcomeUnknown, ProviderItem, Reasoning, ResultDocument, ResultImage,
  ResultText, Succeeded, ToolResult, ToolResultMessage, ToolUse, UserDocument,
  UserImage, UserMessage, UserText, create_provider_data,
}
import dream_agent/openai.{
  Automatic, HighDetail, LowDetail, OriginalDetail, PendingCall,
  StartConversation, Stateless, create_openai_model, create_request,
  serialize_request,
}
import dream_agent/provider.{
  type ModelRequest, CurrentInstructions, HighEffort, LongCache, LowEffort,
  MaximumEffort, Model, ModelOptions, ModelRequest, ProviderState, ServerContext,
  ShortCache, StableInstructions, StrictToolDefinition, ToolDefinition,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/json.{int, object, string}
import gleam/option.{Some}
import snippets/response_cache.{response_cache}
import snippets/responses_body.{responses_body}
import snippets/responses_continuation.{responses_continuation}
import snippets/responses_image.{responses_image}

pub fn tests() -> TestSuite {
  describe("Responses input", [
    it("encode explicit cache options in a scoped Responses request", fn() {
      // Arrange
      let turn =
        ModelRequest(..input([]), cache: LongCache, instructions: [
          StableInstructions("policy"),
          StableInstructions("tools"),
          CurrentInstructions("today"),
        ])
      let expected =
        "{\"model\":\"sample\",\"stream\":true,\"max_output_tokens\":50,\"reasoning\":{\"effort\":\"medium\"},\"input\":[{\"type\":\"message\",\"role\":\"developer\",\"content\":\"policy\"},{\"type\":\"message\",\"role\":\"developer\",\"content\":[{\"type\":\"input_text\",\"text\":\"tools\",\"prompt_cache_breakpoint\":{\"mode\":\"explicit\"}}]},{\"type\":\"message\",\"role\":\"developer\",\"content\":\"today\"}],\"store\":false,\"include\":[\"reasoning.encrypted_content\"],\"prompt_cache_key\":\"private-scope\",\"prompt_cache_options\":{\"mode\":\"explicit\",\"ttl\":\"12h\"}}"
      // Act
      let actual = response_cache(create_request(turn, Stateless))
      // Assert
      actual
      |> should
      |> be_equal(Ok(expected))
      |> or_fail_with("Preserve instruction order and the approved lifetime")
    }),
    it("encode implicit cache options in a scoped Responses request", fn() {
      // Arrange
      let turn =
        ModelRequest(..input([]), cache: ShortCache, instructions: [
          StableInstructions("policy"),
          StableInstructions("tools"),
          CurrentInstructions("today"),
        ])
      let expected =
        "{\"model\":\"sample\",\"stream\":true,\"max_output_tokens\":50,\"reasoning\":{\"effort\":\"medium\"},\"input\":[{\"type\":\"message\",\"role\":\"developer\",\"content\":\"policy\"},{\"type\":\"message\",\"role\":\"developer\",\"content\":\"tools\"},{\"type\":\"message\",\"role\":\"developer\",\"content\":\"today\"}],\"store\":false,\"include\":[\"reasoning.encrypted_content\"],\"prompt_cache_key\":\"private-scope\",\"prompt_cache_options\":{\"mode\":\"implicit\",\"ttl\":\"30m\"}}"
      // Act
      let actual = response_cache(create_request(turn, Stateless))
      // Assert
      actual
      |> should
      |> be_equal(Ok(expected))
      |> or_fail_with("Preserve instruction order and the approved lifetime")
    }),
    it("reject an unbound key or a request without a stable prefix", fn() {
      // Arrange
      let unbound = ModelRequest(..input([]), cache: ShortCache, cache_key: "")
      let changing =
        ModelRequest(..input([]), cache: LongCache, instructions: [
          CurrentInstructions("today"),
        ])
      let failure = Error(InvalidRequest(UnsupportedCache))
      // Act
      let actual = #(
        response_cache(create_request(unbound, Stateless)),
        response_cache(create_request(changing, Stateless)),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(failure, failure))
      |> or_fail_with(
        "Never mark a changing instruction or silently discard the policy",
      )
    }),
    it("keep cache options absent when no marks are requested", fn() {
      // Arrange
      let turn = input([])
      // Act
      let actual = response_cache(create_request(turn, Stateless))
      // Assert
      actual
      |> should
      |> be_equal(encode(turn))
      |> or_fail_with(
        "Do not expose a scope or add marks to an ordinary request",
      )
    }),
    it(
      "encode an independent request without private context identifiers",
      fn() {
        // Act
        let actual = responses_body("sample", LowEffort, 50)

        // Assert
        actual
        |> should
        |> be_equal(Ok(
          "{\"model\":\"sample\",\"stream\":true,\"max_output_tokens\":50,\"reasoning\":{\"effort\":\"low\"},\"input\":[{\"type\":\"message\",\"role\":\"developer\",\"content\":\"Translate into Italian.\"},{\"type\":\"message\",\"role\":\"user\",\"content\":[{\"type\":\"input_text\",\"text\":\"Good morning\"}]}],\"store\":false,\"include\":[\"reasoning.encrypted_content\"]}",
        ))
        |> or_fail_with(
          "Expected the operation to encode an independent request without private context identifiers",
        )
      },
    ),
    it(
      "keep instructions, assistant text, parallel calls and observations in their original order",
      fn() {
        // Arrange
        let messages = [
          UserMessage([UserText("Look up"), Notice("peer", "update")]),
          AssistantMessage([
            AssistantText("Sure"),
            ToolUse("one", "lookup", object([#("order", int(5))])),
            ToolUse("two", "price", object([])),
          ]),
          ToolResultMessage([
            ToolResult("two", "price", [ResultText("10")], Succeeded),
            ToolResult("one", "lookup", [ResultText("found")], Succeeded),
          ]),
          UserMessage([UserText("Thanks")]),
        ]
        let body =
          ModelRequest(
            ..input(messages),
            instructions: [
              CurrentInstructions("Now"),
              StableInstructions("Stable"),
            ],
            effort: HighEffort,
            tools: [
              ToolDefinition("lookup", "Look up", object([])),
              StrictToolDefinition("price", "Price", object([])),
            ],
            output: Some(object([#("type", string("object"))])),
          )

        // Act
        let actual = encode(body)

        // Assert
        actual
        |> should
        |> be_equal(Ok(
          "{\"model\":\"sample\",\"stream\":true,\"max_output_tokens\":50,\"reasoning\":{\"effort\":\"high\"},\"input\":[{\"type\":\"message\",\"role\":\"developer\",\"content\":\"Now\"},{\"type\":\"message\",\"role\":\"developer\",\"content\":\"Stable\"},{\"type\":\"message\",\"role\":\"user\",\"content\":[{\"type\":\"input_text\",\"text\":\"Look up\"},{\"type\":\"input_text\",\"text\":\"{\\\"type\\\":\\\"notice\\\",\\\"from\\\":\\\"peer\\\",\\\"text\\\":\\\"update\\\"}\"}]},{\"type\":\"message\",\"role\":\"assistant\",\"content\":\"Sure\"},{\"type\":\"function_call\",\"call_id\":\"one\",\"name\":\"lookup\",\"arguments\":\"{\\\"order\\\":5}\"},{\"type\":\"function_call\",\"call_id\":\"two\",\"name\":\"price\",\"arguments\":\"{}\"},{\"type\":\"function_call_output\",\"call_id\":\"two\",\"output\":[{\"type\":\"input_text\",\"text\":\"10\"}]},{\"type\":\"function_call_output\",\"call_id\":\"one\",\"output\":[{\"type\":\"input_text\",\"text\":\"found\"}]},{\"type\":\"message\",\"role\":\"user\",\"content\":[{\"type\":\"input_text\",\"text\":\"Thanks\"}]}],\"store\":false,\"include\":[\"reasoning.encrypted_content\"],\"tools\":[{\"type\":\"function\",\"name\":\"lookup\",\"description\":\"Look up\",\"parameters\":{},\"strict\":false},{\"type\":\"function\",\"name\":\"price\",\"description\":\"Price\",\"parameters\":{},\"strict\":true}],\"text\":{\"format\":{\"type\":\"json_schema\",\"name\":\"response\",\"schema\":{\"type\":\"object\"}}}}",
        ))
        |> or_fail_with(
          "Expected the operation to keep instructions, assistant text, parallel calls and observations in their original order",
        )
      },
    ),
    it("request storage only for an explicit new conversation", fn() {
      // Arrange
      let body =
        ModelRequest(
          ..input([UserMessage([UserText("Start")])]),
          effort: MaximumEffort,
        )

      // Act
      let actual = create_request(body, StartConversation) |> serialize_request

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"stream\":true,\"max_output_tokens\":50,\"reasoning\":{\"effort\":\"max\"},\"input\":[{\"type\":\"message\",\"role\":\"user\",\"content\":[{\"type\":\"input_text\",\"text\":\"Start\"}]}],\"store\":true}",
      ))
      |> or_fail_with(
        "Expected the operation to request storage only for an explicit new conversation",
      )
    }),
    it(
      "correlate a delta with the held response without repeating the prior exchange",
      fn() {
        // Act
        let actual =
          responses_continuation(previous(), ["source-1", "source-2"], [
            PendingCall("one", "lookup"),
          ])

        // Assert
        actual
        |> should
        |> be_equal(Ok(
          "{\"model\":\"sample\",\"stream\":true,\"max_output_tokens\":50,\"reasoning\":{\"effort\":\"medium\"},\"input\":[{\"type\":\"function_call_output\",\"call_id\":\"one\",\"output\":[{\"type\":\"input_text\",\"text\":\"found\"}]}],\"store\":true,\"previous_response_id\":\"resp_previous\"}",
        ))
        |> or_fail_with(
          "Expected the operation to correlate a delta with the held response without repeating the prior exchange",
        )
      },
    ),
    it("avoid carrying a previous ID into a stateless request", fn() {
      // Act
      let actual = encode(previous())

      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with(
        "Expected the operation to avoid carrying a previous ID into a stateless request",
      )
    }),
    it("refuse a previous ID in a new conversation", fn() {
      // Act
      let actual =
        create_request(previous(), StartConversation) |> serialize_request

      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with(
        "Expected the operation to refuse a previous ID in a new conversation",
      )
    }),
    it(
      "refuse to treat a delta as a complete request when state is missing",
      fn() {
        // Act
        let actual =
          responses_continuation(input([results()]), ["source-1"], [
            PendingCall("one", "lookup"),
          ])

        // Assert
        actual
        |> should
        |> be_equal(Error(StateMismatch))
        |> or_fail_with(
          "Expected the operation to refuse to treat a delta as a complete request when state is missing",
        )
      },
    ),
    it("refuse changed source permissions on the previous response", fn() {
      // Act
      let actual =
        responses_continuation(previous(), ["source-1"], [
          PendingCall("one", "lookup"),
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with(
        "Expected the operation to refuse changed source permissions on the previous response",
      )
    }),
    it("refuse a result for a different pending function", fn() {
      // Act
      let actual =
        responses_continuation(previous(), ["source-1", "source-2"], [
          PendingCall("one", "different"),
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidToolCorrelation)))
      |> or_fail_with(
        "Expected the operation to refuse a result for a different pending function",
      )
    }),
    it("refuse ambiguous outstanding call IDs", fn() {
      // Act
      let actual =
        responses_continuation(previous(), ["source-1", "source-2"], [
          PendingCall("one", "lookup"),
          PendingCall("one", "lookup"),
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidToolCorrelation)))
      |> or_fail_with(
        "Expected the operation to refuse ambiguous outstanding call IDs",
      )
    }),
    it("refuse a request for a different provider", fn() {
      // Act
      let actual = encode(request([]))

      // Assert
      actual
      |> should
      |> be_equal(Error(ProviderMismatch))
      |> or_fail_with(
        "Expected the operation to refuse a request for a different provider",
      )
    }),
    it("reject unrecognized provider parameters", fn() {
      // Arrange
      let body = input([])
      let model =
        Model(..body.model, options: ModelOptions([#("store", int(1))]))

      // Act
      let actual = encode(ModelRequest(..body, model: model))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedModelOptions)))
      |> or_fail_with(
        "Expected the operation to reject unrecognized provider parameters",
      )
    }),
    it("reject an unavailable server context feature", fn() {
      // Act
      let actual =
        encode(ModelRequest(..input([]), context: ServerContext(False, True)))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedContext)))
      |> or_fail_with(
        "Expected the operation to reject an unavailable server context feature",
      )
    }),
    it("refuse to discard an unsupported cache setting", fn() {
      // Act
      let actual = encode(ModelRequest(..input([]), cache: ShortCache))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedCache)))
      |> or_fail_with(
        "Expected the operation to refuse to discard an unsupported cache setting",
      )
    }),
    it("refuse unverified private items", fn() {
      // Arrange
      let data =
        create_provider_data(
          provider: "openai",
          kind: "text",
          payload: string("private"),
        )

      // Act
      let actual = encode(input([AssistantMessage([ProviderItem(data)])]))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedProviderItem)))
      |> or_fail_with(
        "Expected the operation to refuse unverified private items",
      )
    }),
    it("refuse provider reasoning outside its original binding", fn() {
      // Arrange
      let data =
        create_provider_data(
          provider: "anthropic",
          kind: "signed_thinking",
          payload: string("private"),
        )

      // Act
      let actual =
        encode(input([AssistantMessage([Reasoning("summary", data)])]))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedReasoning)))
      |> or_fail_with(
        "Expected the operation to refuse provider reasoning outside its original binding",
      )
    }),
    it("reject an image without a fidelity setting", fn() {
      // Act
      let actual =
        encode(input([UserMessage([UserImage("image/png", <<255>>)])]))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(MissingImageDetail)))
      |> or_fail_with(
        "Expected the operation to reject an image without a fidelity setting",
      )
    }),
    it("reject a partial byte without padding it", fn() {
      // Act
      let actual =
        encode(
          input([UserMessage([UserDocument("text/plain", "memo", <<1:1>>)])]),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(PartialByte)))
      |> or_fail_with(
        "Expected the operation to reject a partial byte without padding it",
      )
    }),
    it("carry image and document bytes from the user and tool", fn() {
      // Arrange
      let body =
        input([
          UserMessage([
            UserImage("image/png", <<255>>),
            UserDocument("text/plain", "memo", <<"ok">>),
          ]),
          proposal(),
          ToolResultMessage([
            ToolResult(
              "one",
              "lookup",
              [
                ResultDocument("text/plain", "notes", <<"ok">>),
                ResultImage("image/png", <<255>>),
              ],
              Succeeded,
            ),
          ]),
        ])

      // Act
      let actual = responses_image(body, HighDetail)

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"stream\":true,\"max_output_tokens\":50,\"reasoning\":{\"effort\":\"medium\"},\"input\":[{\"type\":\"message\",\"role\":\"user\",\"content\":[{\"type\":\"input_image\",\"image_url\":\"data:image/png;base64,/w==\",\"detail\":\"high\"},{\"type\":\"input_file\",\"filename\":\"memo\",\"file_data\":\"data:text/plain;base64,b2s=\"}]},{\"type\":\"function_call\",\"call_id\":\"one\",\"name\":\"lookup\",\"arguments\":\"{}\"},{\"type\":\"function_call_output\",\"call_id\":\"one\",\"output\":[{\"type\":\"input_file\",\"filename\":\"notes\",\"file_data\":\"data:text/plain;base64,b2s=\"},{\"type\":\"input_image\",\"image_url\":\"data:image/png;base64,/w==\",\"detail\":\"high\"}]}],\"store\":false,\"include\":[\"reasoning.encrypted_content\"]}",
      ))
      |> or_fail_with(
        "Expected the operation to carry image and document bytes from the user and tool",
      )
    }),
    it("preserve the chosen image detail of auto", fn() {
      // Act
      let actual =
        responses_image(
          input([UserMessage([UserImage("image/png", <<255>>)])]),
          Automatic,
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"stream\":true,\"max_output_tokens\":50,\"reasoning\":{\"effort\":\"medium\"},\"input\":[{\"type\":\"message\",\"role\":\"user\",\"content\":[{\"type\":\"input_image\",\"image_url\":\"data:image/png;base64,/w==\",\"detail\":\"auto\"}]}],\"store\":false,\"include\":[\"reasoning.encrypted_content\"]}",
      ))
      |> or_fail_with(
        "Expected the operation to preserve the chosen image detail of auto",
      )
    }),
    it("preserve the chosen image detail of original", fn() {
      // Act
      let actual =
        responses_image(
          input([UserMessage([UserImage("image/png", <<255>>)])]),
          OriginalDetail,
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"stream\":true,\"max_output_tokens\":50,\"reasoning\":{\"effort\":\"medium\"},\"input\":[{\"type\":\"message\",\"role\":\"user\",\"content\":[{\"type\":\"input_image\",\"image_url\":\"data:image/png;base64,/w==\",\"detail\":\"original\"}]}],\"store\":false,\"include\":[\"reasoning.encrypted_content\"]}",
      ))
      |> or_fail_with(
        "Expected the operation to preserve the chosen image detail of original",
      )
    }),
    it("preserve the chosen image detail of low", fn() {
      // Act
      let actual =
        responses_image(
          input([UserMessage([UserImage("image/png", <<255>>)])]),
          LowDetail,
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"stream\":true,\"max_output_tokens\":50,\"reasoning\":{\"effort\":\"medium\"},\"input\":[{\"type\":\"message\",\"role\":\"user\",\"content\":[{\"type\":\"input_image\",\"image_url\":\"data:image/png;base64,/w==\",\"detail\":\"low\"}]}],\"store\":false,\"include\":[\"reasoning.encrypted_content\"]}",
      ))
      |> or_fail_with(
        "Expected the operation to preserve the chosen image detail of low",
      )
    }),
    it("reject a previous response from a different provider", fn() {
      // Arrange
      let state =
        ProviderState("anthropic", "private-scope", "resp_previous", [
          "source-1",
        ])
      let body = ModelRequest(..previous(), state: Some(state))

      // Act
      let actual =
        responses_continuation(body, ["source-1"], [
          PendingCall("one", "lookup"),
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with(
        "Expected the operation to reject a previous response from a different provider",
      )
    }),
    it("reject a previous response bound to another audience", fn() {
      // Arrange
      let state =
        ProviderState("openai", "elsewhere", "resp_previous", ["source-1"])
      let body = ModelRequest(..previous(), state: Some(state))

      // Act
      let actual =
        responses_continuation(body, ["source-1"], [
          PendingCall("one", "lookup"),
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with(
        "Expected the operation to reject a previous response bound to another audience",
      )
    }),
    it("reject an empty previous response identifier", fn() {
      // Arrange
      let state = ProviderState("openai", "private-scope", "", ["source-1"])
      let body = ModelRequest(..previous(), state: Some(state))

      // Act
      let actual =
        responses_continuation(body, ["source-1"], [
          PendingCall("one", "lookup"),
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with(
        "Expected the operation to reject an empty previous response identifier",
      )
    }),
    it("reject a reference without provenance", fn() {
      // Arrange
      let state = ProviderState("openai", "private-scope", "resp_previous", [])
      let body = ModelRequest(..previous(), state: Some(state))

      // Act
      let actual =
        responses_continuation(body, [], [PendingCall("one", "lookup")])

      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with(
        "Expected the operation to reject a reference without provenance",
      )
    }),
    it("reject a missing observation", fn() {
      // Act
      let actual = encode(input([proposal()]))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidToolCorrelation)))
      |> or_fail_with("Expected the operation to reject a missing observation")
    }),
    it("reject an orphan observation", fn() {
      // Act
      let actual = encode(input([results()]))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidToolCorrelation)))
      |> or_fail_with("Expected the operation to reject an orphan observation")
    }),
    it("reject a user reply between tool proposal and observation", fn() {
      // Act
      let actual =
        encode(input([proposal(), UserMessage([UserText("next")]), results()]))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidToolCorrelation)))
      |> or_fail_with(
        "Expected the operation to reject a user reply between tool proposal and observation",
      )
    }),
    it("reject another assistant turn before all observations arrive", fn() {
      // Act
      let actual = encode(input([proposal(), proposal(), results()]))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidToolCorrelation)))
      |> or_fail_with(
        "Expected the operation to reject another assistant turn before all observations arrive",
      )
    }),
    it("reject an empty observation list", fn() {
      // Act
      let actual = encode(input([proposal(), ToolResultMessage([])]))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidToolCorrelation)))
      |> or_fail_with(
        "Expected the operation to reject an empty observation list",
      )
    }),
    it("reject a duplicate function call", fn() {
      // Act
      let actual =
        encode(
          input([
            AssistantMessage([
              ToolUse("one", "lookup", object([])),
              ToolUse("one", "lookup", object([])),
            ]),
            results(),
          ]),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidToolCorrelation)))
      |> or_fail_with(
        "Expected the operation to reject a duplicate function call",
      )
    }),
    it("preserve the meaning of an empty success", fn() {
      // Arrange
      let reply =
        ToolResultMessage([ToolResult("one", "lookup", [], Succeeded)])

      // Act
      let actual = encode(input([proposal(), reply]))

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"stream\":true,\"max_output_tokens\":50,\"reasoning\":{\"effort\":\"medium\"},\"input\":[{\"type\":\"function_call\",\"call_id\":\"one\",\"name\":\"lookup\",\"arguments\":\"{}\"},{\"type\":\"function_call_output\",\"call_id\":\"one\",\"output\":\"\"}],\"store\":false,\"include\":[\"reasoning.encrypted_content\"]}",
      ))
      |> or_fail_with(
        "Expected the operation to preserve the meaning of an empty success",
      )
    }),
    it("preserve the meaning of a failed attempt", fn() {
      // Arrange
      let reply = ToolResultMessage([ToolResult("one", "lookup", [], Failed)])

      // Act
      let actual = encode(input([proposal(), reply]))

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"stream\":true,\"max_output_tokens\":50,\"reasoning\":{\"effort\":\"medium\"},\"input\":[{\"type\":\"function_call\",\"call_id\":\"one\",\"name\":\"lookup\",\"arguments\":\"{}\"},{\"type\":\"function_call_output\",\"call_id\":\"one\",\"output\":[{\"type\":\"input_text\",\"text\":\"Tool call failed.\"}]}],\"store\":false,\"include\":[\"reasoning.encrypted_content\"]}",
      ))
      |> or_fail_with(
        "Expected the operation to preserve the meaning of a failed attempt",
      )
    }),
    it("preserve the meaning of a private denial", fn() {
      // Arrange
      let reply =
        ToolResultMessage([
          ToolResult("one", "lookup", [], Denied("private", "reason")),
        ])

      // Act
      let actual = encode(input([proposal(), reply]))

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"stream\":true,\"max_output_tokens\":50,\"reasoning\":{\"effort\":\"medium\"},\"input\":[{\"type\":\"function_call\",\"call_id\":\"one\",\"name\":\"lookup\",\"arguments\":\"{}\"},{\"type\":\"function_call_output\",\"call_id\":\"one\",\"output\":[{\"type\":\"input_text\",\"text\":\"Tool call denied.\"}]}],\"store\":false,\"include\":[\"reasoning.encrypted_content\"]}",
      ))
      |> or_fail_with(
        "Expected the operation to preserve the meaning of a private denial",
      )
    }),
    it("preserve the meaning of a private cancellation", fn() {
      // Arrange
      let reply =
        ToolResultMessage([
          ToolResult("one", "lookup", [], Cancelled("private", "reason")),
        ])

      // Act
      let actual = encode(input([proposal(), reply]))

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"stream\":true,\"max_output_tokens\":50,\"reasoning\":{\"effort\":\"medium\"},\"input\":[{\"type\":\"function_call\",\"call_id\":\"one\",\"name\":\"lookup\",\"arguments\":\"{}\"},{\"type\":\"function_call_output\",\"call_id\":\"one\",\"output\":[{\"type\":\"input_text\",\"text\":\"Tool call cancelled.\"}]}],\"store\":false,\"include\":[\"reasoning.encrypted_content\"]}",
      ))
      |> or_fail_with(
        "Expected the operation to preserve the meaning of a private cancellation",
      )
    }),
    it("preserve the meaning of an uncertain effect", fn() {
      // Arrange
      let reply =
        ToolResultMessage([ToolResult("one", "lookup", [], OutcomeUnknown)])

      // Act
      let actual = encode(input([proposal(), reply]))

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"stream\":true,\"max_output_tokens\":50,\"reasoning\":{\"effort\":\"medium\"},\"input\":[{\"type\":\"function_call\",\"call_id\":\"one\",\"name\":\"lookup\",\"arguments\":\"{}\"},{\"type\":\"function_call_output\",\"call_id\":\"one\",\"output\":[{\"type\":\"input_text\",\"text\":\"Outcome unknown. The action may have taken effect.\"}]}],\"store\":false,\"include\":[\"reasoning.encrypted_content\"]}",
      ))
      |> or_fail_with(
        "Expected the operation to preserve the meaning of an uncertain effect",
      )
    }),
  ])
}

fn input(messages: List(Message)) -> ModelRequest {
  ModelRequest(..request(messages), model: create_openai_model("sample"))
}

fn encode(request: ModelRequest) -> Result(String, ProviderFailure) {
  create_request(request, Stateless) |> serialize_request
}

fn previous() -> ModelRequest {
  let state =
    ProviderState("openai", "private-scope", "resp_previous", [
      "source-1",
      "source-2",
    ])
  ModelRequest(..input([results()]), state: Some(state))
}

fn results() -> Message {
  ToolResultMessage([
    ToolResult("one", "lookup", [ResultText("found")], Succeeded),
  ])
}

fn proposal() -> Message {
  AssistantMessage([ToolUse("one", "lookup", object([]))])
}
