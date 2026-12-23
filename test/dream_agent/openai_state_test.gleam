//// Check held and stateless provider history without a network connection.

import dream_agent/anthropic_test.{request}
import dream_agent/failure.{
  type ProviderFailure, InvalidProviderData, InvalidRequest, ResponseUnreadable,
  StateMismatch, UnsupportedReasoning,
}
import dream_agent/message.{
  type Message, AssistantMessage, Reasoning, UserMessage, UserText,
  create_provider_data, deserialize_message, serialize_message,
}
import dream_agent/openai.{
  ContinueConversation, StartConversation, Stateless, create_openai_model,
  create_request, serialize_request,
}
import dream_agent/provider.{
  type ModelRequest, type ModelResponse, ModelRequest, ProviderState,
  ReasoningDelta, TextDelta,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/bit_array.{from_string}
import gleam/dynamic/decode.{DecodeError}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/json.{UnableToDecode, string}
import gleam/option.{None, Some}
import gleam/string.{concat}
import snippets/held_response.{held_response}
import snippets/streamed_response.{streamed_response}

pub fn tests() -> TestSuite {
  describe("Private Responses state", [
    it("return the initial authorized source sequence", fn() {
      // Arrange
      let body = create_request(question(), StartConversation)
      let assert Ok(response) =
        held_response(
          body,
          ["a"],
          [
            from_string(
              concat([
                "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
                "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
              ]),
            ),
          ],
          new_subject(),
        )

      // Act
      let actual = response.state

      // Assert
      actual
      |> should
      |> be_equal(Some(ProviderState("openai", "private-scope", "resp", ["a"])))
      |> or_fail_with(
        "Expected the operation to return the initial authorized source sequence",
      )
    }),
    it("preserve earlier sources in order when resuming", fn() {
      // Arrange
      let prior = ProviderState("openai", "private-scope", "old", ["a", "b"])
      let next = ModelRequest(..question(), state: Some(prior))
      let body = create_request(next, ContinueConversation(["a", "b"], []))
      let assert Ok(response) =
        held_response(
          body,
          ["c"],
          [
            from_string(
              concat([
                "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
                "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
              ]),
            ),
          ],
          new_subject(),
        )

      // Act
      let actual = response.state

      // Assert
      actual
      |> should
      |> be_equal(
        Some(ProviderState("openai", "private-scope", "resp", ["a", "b", "c"])),
      )
      |> or_fail_with(
        "Expected the operation to preserve earlier sources in order when resuming",
      )
    }),
    it("reject a private request for held state", fn() {
      // Arrange
      let body = create_request(question(), Stateless)

      // Act
      let actual =
        held_response(
          body,
          ["a"],
          [
            from_string(
              concat([
                "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
                "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
              ]),
            ),
          ],
          new_subject(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with(
        "Expected the operation to reject a private request for held state",
      )
    }),
    it("reject an untraceable first turn", fn() {
      // Arrange
      let body = create_request(question(), StartConversation)

      // Act
      let actual =
        held_response(
          body,
          [],
          [
            from_string(
              concat([
                "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
                "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
              ]),
            ),
          ],
          new_subject(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with(
        "Expected the operation to reject an untraceable first turn",
      )
    }),
    it("reject an untraceable continuation", fn() {
      // Arrange
      let prior = ProviderState("openai", "private-scope", "old", ["a", "b"])
      let next = ModelRequest(..question(), state: Some(prior))
      let body = create_request(next, ContinueConversation(["a", "b"], []))

      // Act
      let actual =
        held_response(
          body,
          [],
          [
            from_string(
              concat([
                "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
                "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
              ]),
            ),
          ],
          new_subject(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with(
        "Expected the operation to reject an untraceable continuation",
      )
    }),
    it("reject missing identities even when another is present", fn() {
      // Arrange
      let body = create_request(question(), StartConversation)

      // Act
      let actual =
        held_response(
          body,
          ["a", ""],
          [
            from_string(
              concat([
                "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
                "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
              ]),
            ),
          ],
          new_subject(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with(
        "Expected the operation to reject missing identities even when another is present",
      )
    }),
    it("reject a stale context before accepting a reply", fn() {
      // Arrange
      let prior = ProviderState("openai", "other", "old", ["a", "b"])
      let next = ModelRequest(..question(), state: Some(prior))
      let body = create_request(next, ContinueConversation(["a", "b"], []))

      // Act
      let actual =
        held_response(
          body,
          ["c"],
          [
            from_string(
              concat([
                "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
                "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
              ]),
            ),
          ],
          new_subject(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with(
        "Expected the operation to reject a stale context before accepting a reply",
      )
    }),
    it("refuse a previously cleared binding", fn() {
      // Arrange
      let body = create_request(question(), ContinueConversation(["a"], []))

      // Act
      let actual =
        held_response(
          body,
          ["c"],
          [
            from_string(
              concat([
                "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
                "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
              ]),
            ),
          ],
          new_subject(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with(
        "Expected the operation to refuse a previously cleared binding",
      )
    }),
    it("refuse a revoked source", fn() {
      // Arrange
      let prior = ProviderState("openai", "private-scope", "old", ["a", "b"])
      let next = ModelRequest(..question(), state: Some(prior))
      let body = create_request(next, ContinueConversation(["b"], []))

      // Act
      let actual =
        held_response(
          body,
          ["c"],
          [
            from_string(
              concat([
                "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
                "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
              ]),
            ),
          ],
          new_subject(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(StateMismatch))
      |> or_fail_with("Expected the operation to refuse a revoked source")
    }),
    it("leave incomplete work without a continuation handle", fn() {
      // Arrange
      let body = create_request(question(), StartConversation)
      let assert Ok(response) =
        held_response(
          body,
          ["a"],
          [
            from_string(
              concat([
                "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
                "data: {\"type\":\"response.incomplete\",\"response\":{\"id\":\"resp\",\"status\":\"incomplete\",\"output\":[],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}},\"incomplete_details\":{\"reason\":\"max_output_tokens\"}}}\n\n",
              ]),
            ),
          ],
          new_subject(),
        )

      // Act
      let actual = response.state

      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with(
        "Expected the operation to leave incomplete work without a continuation handle",
      )
    }),
    it("keep stateless reasoning independent of the response handle", fn() {
      // Arrange
      let assert Ok(response) =
        read_reply([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[]}}\n\n",
          "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"safe\"}],\"encrypted_content\":\"opaque\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"safe\"}],\"encrypted_content\":\"opaque\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Act
      let actual = response.state

      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with(
        "Expected the operation to keep stateless reasoning independent of the response handle",
      )
    }),
    it("send only the summary to the private event consumer", fn() {
      // Arrange
      let events = new_subject()
      let assert Ok(_) =
        streamed_response(
          [
            from_string(
              concat([
                "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
                "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[]}}\n\n",
                "data: {\"type\":\"response.reasoning_summary_part.added\"}\n\n",
                "data: {\"type\":\"response.reasoning_summary_text.delta\",\"item_id\":\"rs\",\"output_index\":0,\"summary_index\":0,\"delta\":\"safe\"}\n\n",
                "data: {\"type\":\"response.reasoning_summary_text.done\"}\n\n",
                "data: {\"type\":\"response.reasoning_summary_part.done\"}\n\n",
                "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"safe\"}],\"encrypted_content\":\"opaque\"}}\n\n",
                "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"safe\"}],\"encrypted_content\":\"opaque\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
              ]),
            ),
          ],
          events,
        )
      send(events, TextDelta("end"))

      // Act
      let actual = #(receive_forever(events), receive_forever(events))

      // Assert
      actual
      |> should
      |> be_equal(#(ReasoningDelta("safe"), TextDelta("end")))
      |> or_fail_with(
        "Expected the operation to send only the summary to the private event consumer",
      )
    }),
    it("preserve summary boundaries through journal storage", fn() {
      // Arrange
      let assert Ok(response) =
        read_reply([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[]}}\n\n",
          "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"one\"},{\"type\":\"summary_text\",\"text\":\"two\"}],\"encrypted_content\":\"opaque\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"one\"},{\"type\":\"summary_text\",\"text\":\"two\"}],\"encrypted_content\":\"opaque\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])
      let assert Ok(recovered) =
        AssistantMessage(response.parts)
        |> serialize_message
        |> deserialize_message

      // Act
      let actual = encode(recovered)

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"stream\":true,\"max_output_tokens\":50,\"reasoning\":{\"effort\":\"medium\"},\"input\":[{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"one\"},{\"type\":\"summary_text\",\"text\":\"two\"}],\"encrypted_content\":\"opaque\"}],\"store\":false,\"include\":[\"reasoning.encrypted_content\"]}",
      ))
      |> or_fail_with(
        "Expected the operation to preserve summary boundaries through journal storage",
      )
    }),
    it("preserve an empty summary without inventing text", fn() {
      // Arrange
      let assert Ok(response) =
        read_reply([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[]}}\n\n",
          "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[],\"encrypted_content\":\"opaque\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[],\"encrypted_content\":\"opaque\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])
      let assert Ok(recovered) =
        AssistantMessage(response.parts)
        |> serialize_message
        |> deserialize_message

      // Act
      let actual = encode(recovered)

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"stream\":true,\"max_output_tokens\":50,\"reasoning\":{\"effort\":\"medium\"},\"input\":[{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[],\"encrypted_content\":\"opaque\"}],\"store\":false,\"include\":[\"reasoning.encrypted_content\"]}",
      ))
      |> or_fail_with(
        "Expected the operation to preserve an empty summary without inventing text",
      )
    }),
    it("refuse a held summary without ciphertext", fn() {
      // Arrange
      let assert Ok(response) =
        read_reply([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[]}}\n\n",
          "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"safe\"}]}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"safe\"}]}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Act
      let actual = encode(AssistantMessage(response.parts))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedReasoning)))
      |> or_fail_with(
        "Expected the operation to refuse a held summary without ciphertext",
      )
    }),
    it("refuse an empty opaque payload", fn() {
      // Arrange
      let assert Ok(response) =
        read_reply([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[]}}\n\n",
          "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"safe\"}],\"encrypted_content\":\"\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"safe\"}],\"encrypted_content\":\"\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Act
      let actual = encode(AssistantMessage(response.parts))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedReasoning)))
      |> or_fail_with(
        "Expected the operation to refuse an empty opaque payload",
      )
    }),
    it("refuse a missing reasoning identity", fn() {
      // Arrange
      let assert Ok(response) =
        read_reply([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"\",\"summary\":[]}}\n\n",
          "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"safe\"}],\"encrypted_content\":\"opaque\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"type\":\"reasoning\",\"id\":\"\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"safe\"}],\"encrypted_content\":\"opaque\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Act
      let actual = encode(AssistantMessage(response.parts))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedReasoning)))
      |> or_fail_with(
        "Expected the operation to refuse a missing reasoning identity",
      )
    }),
    it("refuse an edited private summary", fn() {
      // Arrange
      let assert Ok(response) =
        read_reply([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[]}}\n\n",
          "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"safe\"}],\"encrypted_content\":\"opaque\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"safe\"}],\"encrypted_content\":\"opaque\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])
      let assert [Reasoning("safe", data)] = response.parts

      // Act
      let actual = encode(AssistantMessage([Reasoning("edited", data)]))

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidRequest(UnsupportedReasoning)))
      |> or_fail_with(
        "Expected the operation to refuse an edited private summary",
      )
    }),
    it("reject malformed provider journal data", fn() {
      // Arrange
      let data =
        create_provider_data(
          provider: "openai",
          kind: "encrypted_reasoning",
          payload: string("bad"),
        )

      // Act
      let actual = encode(AssistantMessage([Reasoning("safe", data)]))

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          InvalidProviderData(
            UnableToDecode([
              DecodeError("Dict", "String", []),
              DecodeError("Dict", "String", []),
              DecodeError("Dict", "String", []),
            ]),
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject malformed provider journal data",
      )
    }),
    it("reject foreign summary parts", fn() {
      // Act
      let actual =
        read_reply([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[{\"type\":\"output_text\",\"text\":\"hidden\"}],\"encrypted_content\":\"opaque\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          InvalidProviderData(
            UnableToDecode([
              DecodeError("reasoning summary text", "Dict", [
                "response",
                "output",
                "0",
                "summary",
                "0",
              ]),
            ]),
          ),
        ),
      )
      |> or_fail_with("Expected the operation to reject foreign summary parts")
    }),
    it("catch a changed summary before accepting its ciphertext", fn() {
      // Act
      let actual =
        read_reply([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[]}}\n\n",
          "data: {\"type\":\"response.reasoning_summary_part.added\"}\n\n",
          "data: {\"type\":\"response.reasoning_summary_text.delta\",\"item_id\":\"rs\",\"output_index\":0,\"summary_index\":0,\"delta\":\"safe\"}\n\n",
          "data: {\"type\":\"response.reasoning_summary_text.done\"}\n\n",
          "data: {\"type\":\"response.reasoning_summary_part.done\"}\n\n",
          "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"changed\"}],\"encrypted_content\":\"opaque\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"changed\"}],\"encrypted_content\":\"opaque\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(ResponseUnreadable("Stream fragments disagree with output")),
      )
      |> or_fail_with(
        "Expected the operation to catch a changed summary before accepting its ciphertext",
      )
    }),
    it("withhold reasoning items when output is incomplete", fn() {
      // Arrange
      let assert Ok(response) =
        read_reply([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[]}}\n\n",
          "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"safe\"}],\"encrypted_content\":\"opaque\"}}\n\n",
          "data: {\"type\":\"response.incomplete\",\"response\":{\"id\":\"resp\",\"status\":\"incomplete\",\"output\":[{\"type\":\"reasoning\",\"id\":\"rs\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"safe\"}],\"encrypted_content\":\"opaque\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}},\"incomplete_details\":{\"reason\":\"max_output_tokens\"}}}\n\n",
        ])

      // Act
      let actual = response.parts

      // Assert
      actual
      |> should
      |> be_equal([])
      |> or_fail_with(
        "Expected the operation to withhold reasoning items when output is incomplete",
      )
    }),
  ])
}

fn input(messages: List(Message)) -> ModelRequest {
  ModelRequest(..request(messages), model: create_openai_model("sample"))
}

fn question() -> ModelRequest {
  input([UserMessage([UserText("Next")])])
}

fn encode(message: Message) -> Result(String, ProviderFailure) {
  create_request(input([message]), Stateless) |> serialize_request
}

fn read_reply(frames: List(String)) -> Result(ModelResponse, ProviderFailure) {
  streamed_response([from_string(concat(frames))], new_subject())
}
