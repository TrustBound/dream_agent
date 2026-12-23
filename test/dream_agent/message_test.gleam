//// Exercise the private wire format through the public journal interface.

import dream_agent/error.{type AgentError, AgentError}
import dream_agent/message.{
  type Message, AssistantMessage, AssistantText, Cancelled, Denied, Failed,
  Notice, OutcomeUnknown, ProviderItem, Reasoning, ResultDocument, ResultImage,
  ResultText, Succeeded, ToolResult, ToolResultMessage, ToolUse, UserDocument,
  UserImage, UserMessage, UserText, create_provider_data, deserialize_message,
  get_provider_payload, serialize_message,
}
import dream_agent/outcome.{MessageInvalid}
import dream_errors.{type Error, Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/json.{
  UnableToDecode, UnexpectedEndOfInput, int, null, object, string, to_string,
}
import gleam/option.{type Option, None, Some}
import gleam/result.{map}
import snippets/journal.{journal}
import snippets/provider.{provider}

type Diagnosis {
  InvalidPart
  UnexpectedResult
}

pub fn tests() -> TestSuite {
  describe("Journal messages", [
    it("return the private payload for the originating provider", fn() {
      // Act
      let actual = provider()

      // Assert
      actual
      |> should
      |> be_equal(Some(#("signature", string("abc"))))
      |> or_fail_with(
        "Expected the operation to return the private payload for the originating provider",
      )
    }),
    it("keep private items from a different provider", fn() {
      // Arrange
      let data =
        create_provider_data(provider: "a", kind: "token", payload: null())

      // Act
      let actual = get_provider_payload(data, for: "other")

      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with(
        "Expected the operation to keep private items from a different provider",
      )
    }),
    it("round-trip the guide assistant call", fn() {
      // Act
      let actual = journal()

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          AssistantMessage([
            AssistantText("Checking"),
            ToolUse("c1", "lookup", object([])),
          ]),
        ),
      )
      |> or_fail_with(
        "Expected the operation to round-trip the guide assistant call",
      )
    }),
    it("preserve user content separately from a timer notice", fn() {
      // Arrange

      let message =
        UserMessage([
          UserText("help"),
          Notice("timer", "hello"),
          UserImage("image/png", <<0, 255, 7>>),
          UserDocument("text/plain", "résumé", <<1:1>>),
        ])

      // Act
      let actual = message |> serialize_message |> deserialize_message

      // Assert
      actual
      |> should
      |> be_equal(Ok(message))
      |> or_fail_with(
        "Expected the operation to preserve user content separately from a timer notice",
      )
    }),
    it("preserve an empty user message", fn() {
      // Arrange

      let message = UserMessage([])

      // Act
      let actual = message |> serialize_message |> deserialize_message

      // Assert
      actual
      |> should
      |> be_equal(Ok(message))
      |> or_fail_with(
        "Expected the operation to preserve an empty user message",
      )
    }),
    it("preserve tool results with distinct outcomes and attachments", fn() {
      // Arrange

      let message =
        ToolResultMessage([
          ToolResult(
            "a",
            "read",
            [
              ResultText("yes"),
              ResultImage("image/png", <<0, 1, 255>>),
              ResultDocument("text/plain", "a", <<>>),
            ],
            Succeeded,
          ),
          ToolResult("b", "run", [], Failed),
          ToolResult("c", "pay", [], Denied("guard", "no")),
          ToolResult("d", "buy", [], Cancelled("operator", "stop")),
          ToolResult("e", "refund", [], OutcomeUnknown),
        ])

      // Act
      let actual = message |> serialize_message |> deserialize_message

      // Assert
      actual
      |> should
      |> be_equal(Ok(message))
      |> or_fail_with(
        "Expected the operation to preserve tool results with distinct outcomes and attachments",
      )
    }),
    it("retain interleaved provider items and calls without losing order", fn() {
      // Arrange
      let data =
        create_provider_data(
          provider: "origin",
          kind: "signed",
          payload: string("x\\\"y"),
        )
      let message =
        AssistantMessage([
          AssistantText("start"),
          Reasoning("summary", data),
          ToolUse("a", "read", object([#("number", int(40))])),
          ProviderItem(data),
          ToolUse("b", "write", null()),
          AssistantText("end"),
        ])

      // Act
      let actual = message |> serialize_message |> deserialize_message

      // Assert
      actual
      |> should
      |> be_equal(Ok(message))
      |> or_fail_with(
        "Expected the operation to retain interleaved provider items and calls without losing order",
      )
    }),
    it("keep nested JSON values including null and booleans", fn() {
      // Arrange
      let input =
        "{\"type\":\"assistant\",\"parts\":[{\"type\":\"provider\",\"data\":{\"provider\":\"a\",\"kind\":\"signature\",\"payload\":{\"x\":[1,-2,false,0.25,null,\"a\",{\"inner\":[]}]}}}]}"

      // Act
      let actual = deserialize_message(input) |> map(serialize_message)

      // Assert
      actual
      |> should
      |> be_equal(Ok(input))
      |> or_fail_with(
        "Expected the operation to keep nested JSON values including null and booleans",
      )
    }),
    it("preserve an empty payload object", fn() {
      // Arrange
      let input =
        "{\"type\":\"assistant\",\"parts\":[{\"type\":\"provider\",\"data\":{\"provider\":\"a\",\"kind\":\"signature\",\"payload\":{}}}]}"

      // Act
      let actual = deserialize_message(input) |> map(serialize_message)

      // Assert
      actual
      |> should
      |> be_equal(Ok(input))
      |> or_fail_with(
        "Expected the operation to preserve an empty payload object",
      )
    }),
    it("read the original payload after restoring a journal item", fn() {
      // Arrange
      let data =
        create_provider_data(
          provider: "a",
          kind: "binary",
          payload: string("sealed"),
        )
      let message = AssistantMessage([ProviderItem(data)])

      // Act
      let actual =
        get_restored_data(deserialize_message(serialize_message(message)))

      // Assert
      actual
      |> should
      |> be_equal(Some(#("binary", "\"sealed\"")))
      |> or_fail_with(
        "Expected the operation to read the original payload after restoring a journal item",
      )
    }),
    it("keep the JSON syntax error in the shared error value", fn() {
      // Act
      let actual = deserialize_message("{")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid journal message",
          AgentError(None, None, MessageInvalid(UnexpectedEndOfInput)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to keep the JSON syntax error in the shared error value",
      )
    }),
    it("reject an unknown message type", fn() {
      // Arrange
      let input = "{\"type\":\"bot\"}"

      // Act
      let actual = get_failure(deserialize_message(input))

      // Assert
      actual
      |> should
      |> be_equal(InvalidPart)
      |> or_fail_with(
        "Expected the operation to reject an unknown message type",
      )
    }),
    it("reject an unknown user part", fn() {
      // Arrange
      let input = "{\"type\":\"user\",\"parts\":[{\"type\":\"tool_use\"}]}"

      // Act
      let actual = get_failure(deserialize_message(input))

      // Assert
      actual
      |> should
      |> be_equal(InvalidPart)
      |> or_fail_with("Expected the operation to reject an unknown user part")
    }),
    it("fail the entire message for an unknown assistant part", fn() {
      // Arrange
      let input =
        "{\"type\":\"assistant\",\"parts\":[{\"type\":\"text\",\"text\":\"ok\"},{\"type\":\"unknown\"}]}"

      // Act
      let actual = get_failure(deserialize_message(input))

      // Assert
      actual
      |> should
      |> be_equal(InvalidPart)
      |> or_fail_with(
        "Expected the operation to fail the entire message for an unknown assistant part",
      )
    }),
    it("reject a missing provider payload", fn() {
      // Arrange
      let input =
        "{\"type\":\"assistant\",\"parts\":[{\"type\":\"provider\",\"data\":{\"provider\":\"a\",\"kind\":\"signature\"}}]}"

      // Act
      let actual = get_failure(deserialize_message(input))

      // Assert
      actual
      |> should
      |> be_equal(InvalidPart)
      |> or_fail_with(
        "Expected the operation to reject a missing provider payload",
      )
    }),
    it("reject missing tool arguments", fn() {
      // Arrange
      let input =
        "{\"type\":\"assistant\",\"parts\":[{\"type\":\"tool_use\",\"call_id\":\"a\",\"name\":\"tool\"}]}"

      // Act
      let actual = get_failure(deserialize_message(input))

      // Assert
      actual
      |> should
      |> be_equal(InvalidPart)
      |> or_fail_with("Expected the operation to reject missing tool arguments")
    }),
    it("reject a missing tool call ID", fn() {
      // Arrange
      let input =
        "{\"type\":\"assistant\",\"parts\":[{\"type\":\"tool_use\",\"arguments\":{},\"name\":\"tool\"}]}"

      // Act
      let actual = get_failure(deserialize_message(input))

      // Assert
      actual
      |> should
      |> be_equal(InvalidPart)
      |> or_fail_with("Expected the operation to reject a missing tool call ID")
    }),
    it("reject non-text reasoning summaries", fn() {
      // Arrange
      let input =
        "{\"type\":\"assistant\",\"parts\":[{\"type\":\"reasoning\",\"summary\":33,\"data\":{\"provider\":\"a\",\"kind\":\"sealed\",\"payload\":null}}]}"

      // Act
      let actual = get_failure(deserialize_message(input))

      // Assert
      actual
      |> should
      |> be_equal(InvalidPart)
      |> or_fail_with(
        "Expected the operation to reject non-text reasoning summaries",
      )
    }),
    it("reject notices in tool results", fn() {
      // Arrange
      let input =
        "{\"type\":\"results\",\"results\":[{\"call_id\":\"a\",\"name\":\"read\",\"parts\":[{\"type\":\"notice\"}],\"outcome\":{\"type\":\"failed\"}}]}"

      // Act
      let actual = get_failure(deserialize_message(input))

      // Assert
      actual
      |> should
      |> be_equal(InvalidPart)
      |> or_fail_with(
        "Expected the operation to reject notices in tool results",
      )
    }),
    it("reject unknown tool outcomes", fn() {
      // Arrange
      let input =
        "{\"type\":\"results\",\"results\":[{\"call_id\":\"a\",\"name\":\"read\",\"parts\":[],\"outcome\":{\"type\":\"maybe\"}}]}"

      // Act
      let actual = get_failure(deserialize_message(input))

      // Assert
      actual
      |> should
      |> be_equal(InvalidPart)
      |> or_fail_with("Expected the operation to reject unknown tool outcomes")
    }),
    it("reject invalid base64", fn() {
      // Arrange
      let input =
        "{\"type\":\"user\",\"parts\":[{\"type\":\"image\",\"media_type\":\"application/octet-stream\",\"data\":{\"bits\":8,\"base64\":\"====\"}}]}"

      // Act
      let actual = get_failure(deserialize_message(input))

      // Assert
      actual
      |> should
      |> be_equal(InvalidPart)
      |> or_fail_with("Expected the operation to reject invalid base64")
    }),
    it("reject nonzero padding", fn() {
      // Arrange
      let input =
        "{\"type\":\"user\",\"parts\":[{\"type\":\"image\",\"media_type\":\"application/octet-stream\",\"data\":{\"bits\":1,\"base64\":\"/w==\"}}]}"

      // Act
      let actual = get_failure(deserialize_message(input))

      // Assert
      actual
      |> should
      |> be_equal(InvalidPart)
      |> or_fail_with("Expected the operation to reject nonzero padding")
    }),
    it("reject excess padding", fn() {
      // Arrange
      let input =
        "{\"type\":\"user\",\"parts\":[{\"type\":\"image\",\"media_type\":\"application/octet-stream\",\"data\":{\"bits\":0,\"base64\":\"AA==\"}}]}"

      // Act
      let actual = get_failure(deserialize_message(input))

      // Assert
      actual
      |> should
      |> be_equal(InvalidPart)
      |> or_fail_with("Expected the operation to reject excess padding")
    }),
    it("reject negative bit length", fn() {
      // Arrange
      let input =
        "{\"type\":\"user\",\"parts\":[{\"type\":\"image\",\"media_type\":\"application/octet-stream\",\"data\":{\"bits\":-1,\"base64\":\"AA==\"}}]}"

      // Act
      let actual = get_failure(deserialize_message(input))

      // Assert
      actual
      |> should
      |> be_equal(InvalidPart)
      |> or_fail_with("Expected the operation to reject negative bit length")
    }),
    it("reject missing bytes", fn() {
      // Arrange
      let input =
        "{\"type\":\"user\",\"parts\":[{\"type\":\"image\",\"media_type\":\"application/octet-stream\",\"data\":{\"bits\":16,\"base64\":\"AQ==\"}}]}"

      // Act
      let actual = get_failure(deserialize_message(input))

      // Assert
      actual
      |> should
      |> be_equal(InvalidPart)
      |> or_fail_with("Expected the operation to reject missing bytes")
    }),
  ])
}

fn get_failure(result: Result(Message, Error(AgentError))) -> Diagnosis {
  case result {
    Error(Invalid(
      "Invalid journal message",
      AgentError(None, None, MessageInvalid(UnableToDecode([_, ..]))),
    )) -> InvalidPart
    _ -> UnexpectedResult
  }
}

fn get_restored_data(
  result: Result(Message, Error(AgentError)),
) -> Option(#(String, String)) {
  case result {
    Ok(AssistantMessage([ProviderItem(data)])) -> {
      use #(kind, payload) <- option.map(get_provider_payload(data, for: "a"))
      #(kind, to_string(payload))
    }
    _ -> None
  }
}
