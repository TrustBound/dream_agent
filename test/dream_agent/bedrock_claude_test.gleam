//// Independent Python struct, zlib and Base64 fixtures for Claude on Bedrock.

import dream_agent/anthropic.{create_anthropic_model, serialize_request}
import dream_agent/anthropic_stream_test.{lookup_chunks, restored_turn}
import dream_agent/bedrock.{
  type Request, InvokeModelStream, Request, create_bedrock_model,
  create_claude_request,
}
import dream_agent/failure.{
  type ProviderFailure, InvalidProviderData, InvalidRequest,
  InvalidToolCorrelation, ProviderMismatch, ResponseUnreadable, StateMismatch,
  StreamBroken, StreamRejected, UnsupportedContext, UnsupportedModelOptions,
  UnsupportedProviderItem, UnsupportedReasoning,
}
import dream_agent/message.{
  type AssistantPart, AssistantMessage, AssistantText, ProviderItem, Reasoning,
  ResultText, Succeeded, ToolResult, ToolResultMessage, ToolUse, UserMessage,
  UserText, create_provider_data,
}
import dream_agent/provider.{
  type CachePolicy, type ModelRequest, CurrentInstructions, EndOfTurn, LongCache,
  MediumEffort, Model, ModelOptions, ModelRequest, ModelResponse, NoCache,
  OutputTokensReached, ProviderState, ServerContext, ShortCache,
  StableInstructions, StrictToolDefinition, ToolDefinition,
}
import dream_agent/usage.{Usage}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/bit_array.{base64_decode, from_string}
import gleam/erlang/process.{new_subject}
import gleam/json.{UnexpectedEndOfInput, object, string}
import gleam/option.{None, Some}
import snippets/bedrock_claude.{bedrock_claude}
import snippets/streamed_bedrock_claude.{streamed_bedrock_claude}
import snippets/streamed_message.{streamed_message}

pub fn tests() -> TestSuite {
  describe("Claude on Bedrock", [
    it("put the profile on the signed path and omit direct API fields", fn() {
      // Act
      let actual =
        bedrock_claude(
          "us.anthropic.claude:0",
          "runtime.example",
          "us-west-2",
          MediumEffort,
          50,
        )

      // Assert
      actual
      |> should
      |> be_equal(expected(
        "{\"anthropic_version\":\"bedrock-2023-05-31\",\"max_tokens\":50,\"output_config\":{\"effort\":\"medium\"},\"system\":[{\"type\":\"text\",\"text\":\"Translate into Italian.\"}],\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"Good morning\"}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to put the profile on the signed path and omit direct API fields",
      )
    }),
    it("leave all prefixes unmarked with NoCache", fn() {
      // Act
      let actual = prepare(request(NoCache))

      // Assert
      actual
      |> should
      |> be_equal(expected(
        "{\"anthropic_version\":\"bedrock-2023-05-31\",\"max_tokens\":50,\"output_config\":{\"effort\":\"medium\",\"format\":{\"type\":\"json_schema\",\"schema\":{\"type\":\"object\"}}},\"tools\":[{\"name\":\"one\",\"description\":\"search\",\"input_schema\":{\"type\":\"object\"}},{\"name\":\"two\",\"description\":\"save\",\"input_schema\":{\"type\":\"object\"},\"strict\":true}],\"system\":[{\"type\":\"text\",\"text\":\"first\"},{\"type\":\"text\",\"text\":\"second\"},{\"type\":\"text\",\"text\":\"today\"}],\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"hello\"}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to leave all prefixes unmarked with NoCache",
      )
    }),
    it("mark only the last tool and stable instruction with ShortCache", fn() {
      // Act
      let actual = prepare(request(ShortCache))

      // Assert
      actual
      |> should
      |> be_equal(expected(
        "{\"anthropic_version\":\"bedrock-2023-05-31\",\"max_tokens\":50,\"output_config\":{\"effort\":\"medium\",\"format\":{\"type\":\"json_schema\",\"schema\":{\"type\":\"object\"}}},\"tools\":[{\"name\":\"one\",\"description\":\"search\",\"input_schema\":{\"type\":\"object\"}},{\"name\":\"two\",\"description\":\"save\",\"input_schema\":{\"type\":\"object\"},\"strict\":true,\"cache_control\":{\"type\":\"ephemeral\"}}],\"system\":[{\"type\":\"text\",\"text\":\"first\"},{\"type\":\"text\",\"text\":\"second\",\"cache_control\":{\"type\":\"ephemeral\"}},{\"type\":\"text\",\"text\":\"today\"}],\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"hello\"}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to mark only the last tool and stable instruction with ShortCache",
      )
    }),
    it("mark only the last tool and stable instruction with LongCache", fn() {
      // Act
      let actual = prepare(request(LongCache))

      // Assert
      actual
      |> should
      |> be_equal(expected(
        "{\"anthropic_version\":\"bedrock-2023-05-31\",\"max_tokens\":50,\"output_config\":{\"effort\":\"medium\",\"format\":{\"type\":\"json_schema\",\"schema\":{\"type\":\"object\"}}},\"tools\":[{\"name\":\"one\",\"description\":\"search\",\"input_schema\":{\"type\":\"object\"}},{\"name\":\"two\",\"description\":\"save\",\"input_schema\":{\"type\":\"object\"},\"strict\":true,\"cache_control\":{\"type\":\"ephemeral\"}}],\"system\":[{\"type\":\"text\",\"text\":\"first\"},{\"type\":\"text\",\"text\":\"second\",\"cache_control\":{\"type\":\"ephemeral\"}},{\"type\":\"text\",\"text\":\"today\"}],\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"hello\"}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to mark only the last tool and stable instruction with LongCache",
      )
    }),
    it("leave changing instructions outside the checkpoint", fn() {
      // Act
      let actual =
        prepare(
          ModelRequest(..input(ShortCache), instructions: [
            CurrentInstructions("today"),
          ]),
        )

      // Assert
      actual
      |> should
      |> be_equal(expected(
        "{\"anthropic_version\":\"bedrock-2023-05-31\",\"max_tokens\":50,\"output_config\":{\"effort\":\"medium\"},\"system\":[{\"type\":\"text\",\"text\":\"today\"}],\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"hello\"}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to leave changing instructions outside the checkpoint",
      )
    }),
    it("leave user messages unmarked when no tools or instructions exist", fn() {
      // Act
      let actual = prepare(input(LongCache))

      // Assert
      actual
      |> should
      |> be_equal(expected(
        "{\"anthropic_version\":\"bedrock-2023-05-31\",\"max_tokens\":50,\"output_config\":{\"effort\":\"medium\"},\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"hello\"}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to leave user messages unmarked when no tools or instructions exist",
      )
    }),
    it("encode results before the following user text", fn() {
      // Arrange
      let messages = [
        UserMessage([UserText("hello")]),
        AssistantMessage([ToolUse("id", "lookup", object([]))]),
        ToolResultMessage([
          ToolResult("id", "lookup", [ResultText("found")], Succeeded),
        ]),
        UserMessage([UserText("next")]),
      ]

      // Act
      let actual = prepare(ModelRequest(..input(NoCache), messages: messages))

      // Assert
      actual
      |> should
      |> be_equal(expected(
        "{\"anthropic_version\":\"bedrock-2023-05-31\",\"max_tokens\":50,\"output_config\":{\"effort\":\"medium\"},\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"hello\"}]},{\"role\":\"assistant\",\"content\":[{\"type\":\"tool_use\",\"id\":\"id\",\"name\":\"lookup\",\"input\":{}}]},{\"role\":\"user\",\"content\":[{\"type\":\"tool_result\",\"tool_use_id\":\"id\",\"content\":[{\"type\":\"text\",\"text\":\"found\"}]},{\"type\":\"text\",\"text\":\"next\"}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to encode results before the following user text",
      )
    }),
    it("reject a direct model before signing", fn() {
      // Act
      let actual =
        prepare(
          ModelRequest(..input(ShortCache), model: create_anthropic_model("id")),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(ProviderMismatch))
      |> or_fail_with(
        "Expected the operation to reject a direct model before signing",
      )
    }),
    it("refuse stored provider state", fn() {
      // Act
      let actual =
        prepare(
          ModelRequest(
            ..input(ShortCache),
            state: Some(ProviderState("bedrock", "tenant", "response", [])),
          ),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with("Expected the operation to refuse stored provider state")
    }),
    it("reject server compaction", fn() {
      // Act
      let actual =
        prepare(
          ModelRequest(..input(ShortCache), context: ServerContext(True, False)),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedContext)))
      |> or_fail_with("Expected the operation to reject server compaction")
    }),
    it("reject server context editing with checkpoints", fn() {
      // Act
      let actual =
        prepare(
          ModelRequest(..input(ShortCache), context: ServerContext(False, True)),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedContext)))
      |> or_fail_with(
        "Expected the operation to reject server context editing with checkpoints",
      )
    }),
    it("reject opaque options instead of silently dropping them", fn() {
      // Act
      let actual =
        prepare(
          ModelRequest(
            ..input(ShortCache),
            model: Model(
              ..create_bedrock_model("id"),
              options: ModelOptions([#("x", string("value"))]),
            ),
          ),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedModelOptions)))
      |> or_fail_with(
        "Expected the operation to reject opaque options instead of silently dropping them",
      )
    }),
    it("reject unmatched tool calls", fn() {
      // Act
      let actual =
        prepare(
          ModelRequest(..input(ShortCache), messages: [
            AssistantMessage([ToolUse("id", "lookup", object([]))]),
          ]),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(InvalidToolCorrelation)))
      |> or_fail_with("Expected the operation to reject unmatched tool calls")
    }),
    it("keep direct signatures out of a Bedrock request", fn() {
      // Act
      let actual =
        prepare(ModelRequest(..input(ShortCache), messages: [restored_turn()]))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedReasoning)))
      |> or_fail_with(
        "Expected the operation to keep direct signatures out of a Bedrock request",
      )
    }),
    it("keep direct redactions out of a Bedrock request", fn() {
      // Act
      let actual =
        prepare(
          ModelRequest(..input(ShortCache), messages: [
            AssistantMessage([
              ProviderItem(create_provider_data(
                provider: "anthropic",
                kind: "redacted_thinking",
                payload: string("private"),
              )),
            ]),
          ]),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedProviderItem)))
      |> or_fail_with(
        "Expected the operation to keep direct redactions out of a Bedrock request",
      )
    }),
    it("match a direct Claude tool turn across a split Bedrock frame", fn() {
      // Arrange
      let direct =
        streamed_message(lookup_chunks("{\"x\":1}", "tool_use"), new_subject())
      let assert Ok(_) = direct
      let assert <<head:bytes-size(7), tail:bits>> =
        fixture(
          "AAABEwAAAEtoMHmGDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6ImV5SjBlWEJsSWpvaWJXVnpjMkZuWlY5emRHRnlkQ0lzSW0xbGMzTmhaMlVpT25zaWNtOXNaU0k2SW1GemMybHpkR0Z1ZENJc0ltbGtJam9pY21WemNHOXVjMlVpTENKamIyNTBaVzUwSWpwYlhTd2lkWE5oWjJVaU9uc2lhVzV3ZFhSZmRHOXJaVzV6SWpvM0xDSnZkWFJ3ZFhSZmRHOXJaVzV6SWpveGZYMTkifcDG9sQAAAELAAAASzigpcUNOm1lc3NhZ2UtdHlwZQcABWV2ZW50CzpldmVudC10eXBlBwAFY2h1bmsNOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImJ5dGVzIjoiZXlKMGVYQmxJam9pWTI5dWRHVnVkRjlpYkc5amExOXpkR0Z5ZENJc0ltbHVaR1Y0SWpvd0xDSmpiMjUwWlc1MFgySnNiMk5ySWpwN0luUjVjR1VpT2lKMGIyOXNYM1Z6WlNJc0ltNWhiV1VpT2lKc2IyOXJkWEFpTENKcFpDSTZJbkJ5YjNacFpHVnlMWFZ6WlNJc0ltbHVjSFYwSWpwN2ZYMTkiffiibcYAAADvAAAASy6oF38NOm1lc3NhZ2UtdHlwZQcABWV2ZW50CzpldmVudC10eXBlBwAFY2h1bmsNOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImJ5dGVzIjoiZXlKMGVYQmxJam9pWTI5dWRHVnVkRjlpYkc5amExOWtaV3gwWVNJc0ltbHVaR1Y0SWpvd0xDSmtaV3gwWVNJNmV5SjBlWEJsSWpvaWFXNXdkWFJmYW5OdmJsOWtaV3gwWVNJc0luQmhjblJwWVd4ZmFuTnZiaUk2SW50Y0luaGNJam9pZlgwPSJ9jT23+wAAAOcAAABLHthcvg06bWVzc2FnZS10eXBlBwAFZXZlbnQLOmV2ZW50LXR5cGUHAAVjaHVuaw06Y29udGVudC10eXBlBwAQYXBwbGljYXRpb24vanNvbnsiYnl0ZXMiOiJleUowZVhCbElqb2lZMjl1ZEdWdWRGOWliRzlqYTE5a1pXeDBZU0lzSW1sdVpHVjRJam93TENKa1pXeDBZU0k2ZXlKMGVYQmxJam9pYVc1d2RYUmZhbk52Ymw5a1pXeDBZU0lzSW5CaGNuUnBZV3hmYW5OdmJpSTZJakY5SW4xOSJ9OBeypwAAAJsAAABLIvpRcA06bWVzc2FnZS10eXBlBwAFZXZlbnQLOmV2ZW50LXR5cGUHAAVjaHVuaw06Y29udGVudC10eXBlBwAQYXBwbGljYXRpb24vanNvbnsiYnl0ZXMiOiJleUowZVhCbElqb2lZMjl1ZEdWdWRGOWliRzlqYTE5emRHOXdJaXdpYVc1a1pYZ2lPakI5In2+frKKAAAA3wAAAEuPia/5DTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6ImV5SjBlWEJsSWpvaWJXVnpjMkZuWlY5a1pXeDBZU0lzSW1SbGJIUmhJanA3SW5OMGIzQmZjbVZoYzI5dUlqb2lkRzl2YkY5MWMyVWlmU3dpZFhOaFoyVWlPbnNpYjNWMGNIVjBYM1J2YTJWdWN5STZNVEo5ZlE9PSJ9K31wKQAAAIcAAABLh+or8w06bWVzc2FnZS10eXBlBwAFZXZlbnQLOmV2ZW50LXR5cGUHAAVjaHVuaw06Y29udGVudC10eXBlBwAQYXBwbGljYXRpb24vanNvbnsiYnl0ZXMiOiJleUowZVhCbElqb2liV1Z6YzJGblpWOXpkRzl3SW4wPSJ9WKTdLg==",
        )

      // Act
      let actual = streamed_bedrock_claude([head, tail], new_subject())

      // Assert
      actual
      |> should
      |> be_equal(direct)
      |> or_fail_with(
        "Expected the operation to match a direct Claude tool turn across a split Bedrock frame",
      )
    }),
    it("replay the original proof through Bedrock", fn() {
      // Act
      let actual =
        prepare(
          ModelRequest(..input(NoCache), messages: [
            AssistantMessage(signed_message()),
            UserMessage([UserText("next")]),
          ]),
        )

      // Assert
      actual
      |> should
      |> be_equal(expected(
        "{\"anthropic_version\":\"bedrock-2023-05-31\",\"max_tokens\":50,\"output_config\":{\"effort\":\"medium\"},\"messages\":[{\"role\":\"assistant\",\"content\":[{\"type\":\"thinking\",\"thinking\":\"hint\",\"signature\":\"proof\"},{\"type\":\"redacted_thinking\",\"data\":\"sealed\"},{\"type\":\"text\",\"text\":\"ready\"}]},{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"next\"}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to replay the original proof through Bedrock",
      )
    }),
    it("keep Bedrock signatures out of direct Anthropic requests", fn() {
      // Act
      let actual =
        serialize_request(
          ModelRequest(
            ..input(NoCache),
            model: create_anthropic_model("direct"),
            messages: [AssistantMessage(signed_message())],
          ),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedReasoning)))
      |> or_fail_with(
        "Expected the operation to keep Bedrock signatures out of direct Anthropic requests",
      )
    }),
    it("keep Bedrock redactions out of direct Anthropic requests", fn() {
      // Arrange
      let assert [Reasoning(..), ProviderItem(data), ..] = signed_message()

      // Act
      let actual =
        serialize_request(
          ModelRequest(
            ..input(NoCache),
            model: create_anthropic_model("direct"),
            messages: [AssistantMessage([ProviderItem(data)])],
          ),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedProviderItem)))
      |> or_fail_with(
        "Expected the operation to keep Bedrock redactions out of direct Anthropic requests",
      )
    }),
    it("keep the stop reason and both kinds of cache usage", fn() {
      // Arrange
      let data =
        fixture(
          "AAABYwAAAEuR4plJDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6ImV5SjBlWEJsSWpvaWJXVnpjMkZuWlY5emRHRnlkQ0lzSW0xbGMzTmhaMlVpT25zaWNtOXNaU0k2SW1GemMybHpkR0Z1ZENJc0ltbGtJam9pY21WemNHOXVjMlVpTENKamIyNTBaVzUwSWpwYlhTd2lkWE5oWjJVaU9uc2lhVzV3ZFhSZmRHOXJaVzV6SWpvM0xDSnZkWFJ3ZFhSZmRHOXJaVzV6SWpveExDSmpZV05vWlY5amNtVmhkR2x2Ymw5cGJuQjFkRjkwYjJ0bGJuTWlPaklzSW1OaFkyaGxYM0psWVdSZmFXNXdkWFJmZEc5clpXNXpJam8wZlgxOSJ9LJlF6wAAANcAAABLv/nkOA06bWVzc2FnZS10eXBlBwAFZXZlbnQLOmV2ZW50LXR5cGUHAAVjaHVuaw06Y29udGVudC10eXBlBwAQYXBwbGljYXRpb24vanNvbnsiYnl0ZXMiOiJleUowZVhCbElqb2lZMjl1ZEdWdWRGOWliRzlqYTE5emRHRnlkQ0lzSW1sdVpHVjRJam93TENKamIyNTBaVzUwWDJKc2IyTnJJanA3SW5SNWNHVWlPaUowWlhoMElpd2lkR1Y0ZENJNklpSjlmUT09In2TcSDVAAAA2wAAAEt6CQk5DTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6ImV5SjBlWEJsSWpvaVkyOXVkR1Z1ZEY5aWJHOWphMTlrWld4MFlTSXNJbWx1WkdWNElqb3dMQ0prWld4MFlTSTZleUowZVhCbElqb2lkR1Y0ZEY5a1pXeDBZU0lzSW5SbGVIUWlPaUpEYVdGdklTSjlmUT09In0Z3GYQAAAAmwAAAEsi+lFwDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6ImV5SjBlWEJsSWpvaVkyOXVkR1Z1ZEY5aWJHOWphMTl6ZEc5d0lpd2lhVzVrWlhnaU9qQjkifb5+sooAAADfAAAAS4+Jr/kNOm1lc3NhZ2UtdHlwZQcABWV2ZW50CzpldmVudC10eXBlBwAFY2h1bmsNOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImJ5dGVzIjoiZXlKMGVYQmxJam9pYldWemMyRm5aVjlrWld4MFlTSXNJbVJsYkhSaElqcDdJbk4wYjNCZmNtVmhjMjl1SWpvaVpXNWtYM1IxY200aWZTd2lkWE5oWjJVaU9uc2liM1YwY0hWMFgzUnZhMlZ1Y3lJNk1USjlmUT09In1bMOufAAAAhwAAAEuH6ivzDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6ImV5SjBlWEJsSWpvaWJXVnpjMkZuWlY5emRHOXdJbjA9In1YpN0u",
        )

      // Act
      let actual = streamed_bedrock_claude([data], new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelResponse(
          "response",
          [AssistantText("Ciao!")],
          EndOfTurn,
          Usage(7, 12, 2, 4, 1, 0),
          None,
          None,
        )),
      )
      |> or_fail_with(
        "Expected the operation to keep the stop reason and both kinds of cache usage",
      )
    }),
    it("suppress an unconfirmed tool on a token stop", fn() {
      // Arrange
      let data =
        fixture(
          "AAABEwAAAEtoMHmGDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6ImV5SjBlWEJsSWpvaWJXVnpjMkZuWlY5emRHRnlkQ0lzSW0xbGMzTmhaMlVpT25zaWNtOXNaU0k2SW1GemMybHpkR0Z1ZENJc0ltbGtJam9pY21WemNHOXVjMlVpTENKamIyNTBaVzUwSWpwYlhTd2lkWE5oWjJVaU9uc2lhVzV3ZFhSZmRHOXJaVzV6SWpvM0xDSnZkWFJ3ZFhSZmRHOXJaVzV6SWpveGZYMTkifcDG9sQAAAELAAAASzigpcUNOm1lc3NhZ2UtdHlwZQcABWV2ZW50CzpldmVudC10eXBlBwAFY2h1bmsNOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImJ5dGVzIjoiZXlKMGVYQmxJam9pWTI5dWRHVnVkRjlpYkc5amExOXpkR0Z5ZENJc0ltbHVaR1Y0SWpvd0xDSmpiMjUwWlc1MFgySnNiMk5ySWpwN0luUjVjR1VpT2lKMGIyOXNYM1Z6WlNJc0ltNWhiV1VpT2lKc2IyOXJkWEFpTENKcFpDSTZJbkJ5YjNacFpHVnlMWFZ6WlNJc0ltbHVjSFYwSWpwN2ZYMTkiffiibcYAAADvAAAASy6oF38NOm1lc3NhZ2UtdHlwZQcABWV2ZW50CzpldmVudC10eXBlBwAFY2h1bmsNOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImJ5dGVzIjoiZXlKMGVYQmxJam9pWTI5dWRHVnVkRjlpYkc5amExOWtaV3gwWVNJc0ltbHVaR1Y0SWpvd0xDSmtaV3gwWVNJNmV5SjBlWEJsSWpvaWFXNXdkWFJmYW5OdmJsOWtaV3gwWVNJc0luQmhjblJwWVd4ZmFuTnZiaUk2SW50Y0luaGNJam9pZlgwPSJ9jT23+wAAAOcAAABLHthcvg06bWVzc2FnZS10eXBlBwAFZXZlbnQLOmV2ZW50LXR5cGUHAAVjaHVuaw06Y29udGVudC10eXBlBwAQYXBwbGljYXRpb24vanNvbnsiYnl0ZXMiOiJleUowZVhCbElqb2lZMjl1ZEdWdWRGOWliRzlqYTE5a1pXeDBZU0lzSW1sdVpHVjRJam93TENKa1pXeDBZU0k2ZXlKMGVYQmxJam9pYVc1d2RYUmZhbk52Ymw5a1pXeDBZU0lzSW5CaGNuUnBZV3hmYW5OdmJpSTZJakY5SW4xOSJ9OBeypwAAAJsAAABLIvpRcA06bWVzc2FnZS10eXBlBwAFZXZlbnQLOmV2ZW50LXR5cGUHAAVjaHVuaw06Y29udGVudC10eXBlBwAQYXBwbGljYXRpb24vanNvbnsiYnl0ZXMiOiJleUowZVhCbElqb2lZMjl1ZEdWdWRGOWliRzlqYTE5emRHOXdJaXdpYVc1a1pYZ2lPakI5In2+frKKAAAA3wAAAEuPia/5DTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6ImV5SjBlWEJsSWpvaWJXVnpjMkZuWlY5a1pXeDBZU0lzSW1SbGJIUmhJanA3SW5OMGIzQmZjbVZoYzI5dUlqb2liV0Y0WDNSdmEyVnVjeUo5TENKMWMyRm5aU0k2ZXlKdmRYUndkWFJmZEc5clpXNXpJam94TW4xOSJ91s7bLAAAAIcAAABLh+or8w06bWVzc2FnZS10eXBlBwAFZXZlbnQLOmV2ZW50LXR5cGUHAAVjaHVuaw06Y29udGVudC10eXBlBwAQYXBwbGljYXRpb24vanNvbnsiYnl0ZXMiOiJleUowZVhCbElqb2liV1Z6YzJGblpWOXpkRzl3SW4wPSJ9WKTdLg==",
        )

      // Act
      let actual = streamed_bedrock_claude([data], new_subject())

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
        "Expected the operation to suppress an unconfirmed tool on a token stop",
      )
    }),
    it("require message stop even when a tool looks complete", fn() {
      // Arrange
      let data =
        fixture(
          "AAABEwAAAEtoMHmGDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6ImV5SjBlWEJsSWpvaWJXVnpjMkZuWlY5emRHRnlkQ0lzSW0xbGMzTmhaMlVpT25zaWNtOXNaU0k2SW1GemMybHpkR0Z1ZENJc0ltbGtJam9pY21WemNHOXVjMlVpTENKamIyNTBaVzUwSWpwYlhTd2lkWE5oWjJVaU9uc2lhVzV3ZFhSZmRHOXJaVzV6SWpvM0xDSnZkWFJ3ZFhSZmRHOXJaVzV6SWpveGZYMTkifcDG9sQAAAELAAAASzigpcUNOm1lc3NhZ2UtdHlwZQcABWV2ZW50CzpldmVudC10eXBlBwAFY2h1bmsNOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImJ5dGVzIjoiZXlKMGVYQmxJam9pWTI5dWRHVnVkRjlpYkc5amExOXpkR0Z5ZENJc0ltbHVaR1Y0SWpvd0xDSmpiMjUwWlc1MFgySnNiMk5ySWpwN0luUjVjR1VpT2lKMGIyOXNYM1Z6WlNJc0ltNWhiV1VpT2lKc2IyOXJkWEFpTENKcFpDSTZJbkJ5YjNacFpHVnlMWFZ6WlNJc0ltbHVjSFYwSWpwN2ZYMTkiffiibcYAAADvAAAASy6oF38NOm1lc3NhZ2UtdHlwZQcABWV2ZW50CzpldmVudC10eXBlBwAFY2h1bmsNOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImJ5dGVzIjoiZXlKMGVYQmxJam9pWTI5dWRHVnVkRjlpYkc5amExOWtaV3gwWVNJc0ltbHVaR1Y0SWpvd0xDSmtaV3gwWVNJNmV5SjBlWEJsSWpvaWFXNXdkWFJmYW5OdmJsOWtaV3gwWVNJc0luQmhjblJwWVd4ZmFuTnZiaUk2SW50Y0luaGNJam9pZlgwPSJ9jT23+wAAAOcAAABLHthcvg06bWVzc2FnZS10eXBlBwAFZXZlbnQLOmV2ZW50LXR5cGUHAAVjaHVuaw06Y29udGVudC10eXBlBwAQYXBwbGljYXRpb24vanNvbnsiYnl0ZXMiOiJleUowZVhCbElqb2lZMjl1ZEdWdWRGOWliRzlqYTE5a1pXeDBZU0lzSW1sdVpHVjRJam93TENKa1pXeDBZU0k2ZXlKMGVYQmxJam9pYVc1d2RYUmZhbk52Ymw5a1pXeDBZU0lzSW5CaGNuUnBZV3hmYW5OdmJpSTZJakY5SW4xOSJ9OBeypwAAAJsAAABLIvpRcA06bWVzc2FnZS10eXBlBwAFZXZlbnQLOmV2ZW50LXR5cGUHAAVjaHVuaw06Y29udGVudC10eXBlBwAQYXBwbGljYXRpb24vanNvbnsiYnl0ZXMiOiJleUowZVhCbElqb2lZMjl1ZEdWdWRGOWliRzlqYTE5emRHOXdJaXdpYVc1a1pYZ2lPakI5In2+frKKAAAA3wAAAEuPia/5DTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6ImV5SjBlWEJsSWpvaWJXVnpjMkZuWlY5a1pXeDBZU0lzSW1SbGJIUmhJanA3SW5OMGIzQmZjbVZoYzI5dUlqb2lkRzl2YkY5MWMyVWlmU3dpZFhOaFoyVWlPbnNpYjNWMGNIVjBYM1J2YTJWdWN5STZNVEo5ZlE9PSJ9K31wKQ==",
        )

      // Act
      let actual = streamed_bedrock_claude([data], new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamBroken("Missing terminal event")))
      |> or_fail_with(
        "Expected the operation to require message stop even when a tool looks complete",
      )
    }),
    it("reject an incomplete inner JSON event", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAawAAAEtqzgEtDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6ImV3PT0ifY6xX/k=",
        )

      // Act
      let actual = streamed_bedrock_claude([data], new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidProviderData(UnexpectedEndOfInput)))
      |> or_fail_with(
        "Expected the operation to reject an incomplete inner JSON event",
      )
    }),
    it("reject an out of order inner stop", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAhwAAAEuH6ivzDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6ImV5SjBlWEJsSWpvaWJXVnpjMkZuWlY5emRHOXdJbjA9In1YpN0u",
        )

      // Act
      let actual = streamed_bedrock_claude([data], new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Unexpected message event")))
      |> or_fail_with(
        "Expected the operation to reject an out of order inner stop",
      )
    }),
    it("reject a named Converse event", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAQwAAADErr/3KDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcADG1lc3NhZ2VTdGFydHt9w7R+RQ==",
        )

      // Act
      let actual = streamed_bedrock_claude([data], new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Expected a Bedrock model chunk")))
      |> or_fail_with("Expected the operation to reject a named Converse event")
    }),
    it("keep a Bedrock exception after message stop", fn() {
      // Arrange
      let data =
        fixture(
          "AAABEwAAAEtoMHmGDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6ImV5SjBlWEJsSWpvaWJXVnpjMkZuWlY5emRHRnlkQ0lzSW0xbGMzTmhaMlVpT25zaWNtOXNaU0k2SW1GemMybHpkR0Z1ZENJc0ltbGtJam9pY21WemNHOXVjMlVpTENKamIyNTBaVzUwSWpwYlhTd2lkWE5oWjJVaU9uc2lhVzV3ZFhSZmRHOXJaVzV6SWpvM0xDSnZkWFJ3ZFhSZmRHOXJaVzV6SWpveGZYMTkifcDG9sQAAAELAAAASzigpcUNOm1lc3NhZ2UtdHlwZQcABWV2ZW50CzpldmVudC10eXBlBwAFY2h1bmsNOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImJ5dGVzIjoiZXlKMGVYQmxJam9pWTI5dWRHVnVkRjlpYkc5amExOXpkR0Z5ZENJc0ltbHVaR1Y0SWpvd0xDSmpiMjUwWlc1MFgySnNiMk5ySWpwN0luUjVjR1VpT2lKMGIyOXNYM1Z6WlNJc0ltNWhiV1VpT2lKc2IyOXJkWEFpTENKcFpDSTZJbkJ5YjNacFpHVnlMWFZ6WlNJc0ltbHVjSFYwSWpwN2ZYMTkiffiibcYAAADvAAAASy6oF38NOm1lc3NhZ2UtdHlwZQcABWV2ZW50CzpldmVudC10eXBlBwAFY2h1bmsNOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImJ5dGVzIjoiZXlKMGVYQmxJam9pWTI5dWRHVnVkRjlpYkc5amExOWtaV3gwWVNJc0ltbHVaR1Y0SWpvd0xDSmtaV3gwWVNJNmV5SjBlWEJsSWpvaWFXNXdkWFJmYW5OdmJsOWtaV3gwWVNJc0luQmhjblJwWVd4ZmFuTnZiaUk2SW50Y0luaGNJam9pZlgwPSJ9jT23+wAAAOcAAABLHthcvg06bWVzc2FnZS10eXBlBwAFZXZlbnQLOmV2ZW50LXR5cGUHAAVjaHVuaw06Y29udGVudC10eXBlBwAQYXBwbGljYXRpb24vanNvbnsiYnl0ZXMiOiJleUowZVhCbElqb2lZMjl1ZEdWdWRGOWliRzlqYTE5a1pXeDBZU0lzSW1sdVpHVjRJam93TENKa1pXeDBZU0k2ZXlKMGVYQmxJam9pYVc1d2RYUmZhbk52Ymw5a1pXeDBZU0lzSW5CaGNuUnBZV3hmYW5OdmJpSTZJakY5SW4xOSJ9OBeypwAAAJsAAABLIvpRcA06bWVzc2FnZS10eXBlBwAFZXZlbnQLOmV2ZW50LXR5cGUHAAVjaHVuaw06Y29udGVudC10eXBlBwAQYXBwbGljYXRpb24vanNvbnsiYnl0ZXMiOiJleUowZVhCbElqb2lZMjl1ZEdWdWRGOWliRzlqYTE5emRHOXdJaXdpYVc1a1pYZ2lPakI5In2+frKKAAAA3wAAAEuPia/5DTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6ImV5SjBlWEJsSWpvaWJXVnpjMkZuWlY5a1pXeDBZU0lzSW1SbGJIUmhJanA3SW5OMGIzQmZjbVZoYzI5dUlqb2lkRzl2YkY5MWMyVWlmU3dpZFhOaFoyVWlPbnNpYjNWMGNIVjBYM1J2YTJWdWN5STZNVEo5ZlE9PSJ9K31wKQAAAIcAAABLh+or8w06bWVzc2FnZS10eXBlBwAFZXZlbnQLOmV2ZW50LXR5cGUHAAVjaHVuaw06Y29udGVudC10eXBlBwAQYXBwbGljYXRpb24vanNvbnsiYnl0ZXMiOiJleUowZVhCbElqb2liV1Z6YzJGblpWOXpkRzl3SW4wPSJ9WKTdLgAAAFoAAABGiD7spg06bWVzc2FnZS10eXBlBwAJZXhjZXB0aW9uDzpleGNlcHRpb24tdHlwZQcAGW1vZGVsU3RyZWFtRXJyb3JFeGNlcHRpb25idXN5EuCeyg==",
        )

      // Act
      let actual = streamed_bedrock_claude([data], new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamRejected("modelStreamErrorException", "busy")))
      |> or_fail_with(
        "Expected the operation to keep a Bedrock exception after message stop",
      )
    }),
  ])
}

fn fixture(encoded: String) -> BitArray {
  let assert Ok(data) = base64_decode(encoded)
  data
}

fn input(cache: CachePolicy) -> ModelRequest {
  ModelRequest(
    "private",
    create_bedrock_model("us.anthropic.claude:0"),
    [],
    [],
    [UserMessage([UserText("hello")])],
    None,
    MediumEffort,
    50,
    cache,
    ServerContext(False, False),
    None,
    "tenant",
  )
}

fn request(cache: CachePolicy) -> ModelRequest {
  let schema = object([#("type", string("object"))])
  ModelRequest(
    ..input(cache),
    instructions: [
      CurrentInstructions("today"),
      StableInstructions("first"),
      StableInstructions("second"),
    ],
    tools: [
      ToolDefinition("one", "search", schema),
      StrictToolDefinition("two", "save", schema),
    ],
    output: Some(schema),
  )
}

fn prepare(input: ModelRequest) -> Result(Request, ProviderFailure) {
  create_claude_request(input, host: "runtime.example", region: "us-west-2")
}

fn expected(body: String) -> Result(Request, ProviderFailure) {
  Ok(Request(
    "runtime.example",
    "us-west-2",
    "us.anthropic.claude:0",
    InvokeModelStream,
    from_string(body),
  ))
}

fn signed_message() -> List(AssistantPart) {
  let assert Ok(response) =
    streamed_bedrock_claude(
      [
        fixture(
          "AAABEwAAAEtoMHmGDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6ImV5SjBlWEJsSWpvaWJXVnpjMkZuWlY5emRHRnlkQ0lzSW0xbGMzTmhaMlVpT25zaWNtOXNaU0k2SW1GemMybHpkR0Z1ZENJc0ltbGtJam9pY21WemNHOXVjMlVpTENKamIyNTBaVzUwSWpwYlhTd2lkWE5oWjJVaU9uc2lhVzV3ZFhSZmRHOXJaVzV6SWpvM0xDSnZkWFJ3ZFhSZmRHOXJaVzV6SWpveGZYMTkifcDG9sQAAADfAAAAS4+Jr/kNOm1lc3NhZ2UtdHlwZQcABWV2ZW50CzpldmVudC10eXBlBwAFY2h1bmsNOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImJ5dGVzIjoiZXlKMGVYQmxJam9pWTI5dWRHVnVkRjlpYkc5amExOXpkR0Z5ZENJc0ltbHVaR1Y0SWpvd0xDSmpiMjUwWlc1MFgySnNiMk5ySWpwN0luUjVjR1VpT2lKMGFHbHVhMmx1WnlJc0luUm9hVzVyYVc1bklqb2lJbjE5In16TgEgAAAA4wAAAEvrWPp+DTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6ImV5SjBlWEJsSWpvaVkyOXVkR1Z1ZEY5aWJHOWphMTlrWld4MFlTSXNJbWx1WkdWNElqb3dMQ0prWld4MFlTSTZleUowZVhCbElqb2lkR2hwYm10cGJtZGZaR1ZzZEdFaUxDSjBhR2x1YTJsdVp5STZJbWhwYm5RaWZYMD0ifc87W44AAADnAAAASx7YXL4NOm1lc3NhZ2UtdHlwZQcABWV2ZW50CzpldmVudC10eXBlBwAFY2h1bmsNOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImJ5dGVzIjoiZXlKMGVYQmxJam9pWTI5dWRHVnVkRjlpYkc5amExOWtaV3gwWVNJc0ltbHVaR1Y0SWpvd0xDSmtaV3gwWVNJNmV5SjBlWEJsSWpvaWMybG5ibUYwZFhKbFgyUmxiSFJoSWl3aWMybG5ibUYwZFhKbElqb2ljSEp2YjJZaWZYMD0ifa2fmA0AAACbAAAASyL6UXANOm1lc3NhZ2UtdHlwZQcABWV2ZW50CzpldmVudC10eXBlBwAFY2h1bmsNOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImJ5dGVzIjoiZXlKMGVYQmxJam9pWTI5dWRHVnVkRjlpYkc5amExOXpkRzl3SWl3aWFXNWtaWGdpT2pCOSJ9vn6yigAAAO8AAABLLqgXfw06bWVzc2FnZS10eXBlBwAFZXZlbnQLOmV2ZW50LXR5cGUHAAVjaHVuaw06Y29udGVudC10eXBlBwAQYXBwbGljYXRpb24vanNvbnsiYnl0ZXMiOiJleUowZVhCbElqb2lZMjl1ZEdWdWRGOWliRzlqYTE5emRHRnlkQ0lzSW1sdVpHVjRJam94TENKamIyNTBaVzUwWDJKc2IyTnJJanA3SW5SNWNHVWlPaUp5WldSaFkzUmxaRjkwYUdsdWEybHVaeUlzSW1SaGRHRWlPaUp6WldGc1pXUWlmWDA9In3lYT9TAAAAmwAAAEsi+lFwDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6ImV5SjBlWEJsSWpvaVkyOXVkR1Z1ZEY5aWJHOWphMTl6ZEc5d0lpd2lhVzVrWlhnaU9qRjkifTEcJd0AAADbAAAAS3oJCTkNOm1lc3NhZ2UtdHlwZQcABWV2ZW50CzpldmVudC10eXBlBwAFY2h1bmsNOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImJ5dGVzIjoiZXlKMGVYQmxJam9pWTI5dWRHVnVkRjlpYkc5amExOXpkR0Z5ZENJc0ltbHVaR1Y0SWpveUxDSmpiMjUwWlc1MFgySnNiMk5ySWpwN0luUjVjR1VpT2lKMFpYaDBJaXdpZEdWNGRDSTZJbkpsWVdSNUluMTkife/HzBsAAACbAAAASyL6UXANOm1lc3NhZ2UtdHlwZQcABWV2ZW50CzpldmVudC10eXBlBwAFY2h1bmsNOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImJ5dGVzIjoiZXlKMGVYQmxJam9pWTI5dWRHVnVkRjlpYkc5amExOXpkRzl3SWl3aWFXNWtaWGdpT2pKOSJ9e8qaZQAAAN8AAABLj4mv+Q06bWVzc2FnZS10eXBlBwAFZXZlbnQLOmV2ZW50LXR5cGUHAAVjaHVuaw06Y29udGVudC10eXBlBwAQYXBwbGljYXRpb24vanNvbnsiYnl0ZXMiOiJleUowZVhCbElqb2liV1Z6YzJGblpWOWtaV3gwWVNJc0ltUmxiSFJoSWpwN0luTjBiM0JmY21WaGMyOXVJam9pWlc1a1gzUjFjbTRpZlN3aWRYTmhaMlVpT25zaWIzVjBjSFYwWDNSdmEyVnVjeUk2TVRKOWZRPT0ifVsw658AAACHAAAAS4fqK/MNOm1lc3NhZ2UtdHlwZQcABWV2ZW50CzpldmVudC10eXBlBwAFY2h1bmsNOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImJ5dGVzIjoiZXlKMGVYQmxJam9pYldWemMyRm5aVjl6ZEc5d0luMD0ifVik3S4=",
        ),
      ],
      new_subject(),
    )
  response.parts
}
