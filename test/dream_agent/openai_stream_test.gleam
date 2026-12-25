//// Rebuild private Responses streams with checked identities and terminal evidence.

import dream_agent/failure.{
  type ProviderFailure, InvalidProviderData, RateLimited, ResponseFailed,
  ResponseUnreadable, StreamBroken, StreamRejected,
}
import dream_agent/message.{AssistantText, ToolUse}
import dream_agent/money.{microdollars}
import dream_agent/provider.{
  type ModelEvent, type ModelResponse, EndOfTurn, ModelRefused, ModelResponse,
  OutputTokensReached, ResponseIncomplete, TextDelta, ToolInputDelta,
  ToolUseRequested,
}
import dream_agent/usage.{Priced, Usage, usage_to_cost}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/bit_array.{from_string}
import gleam/dynamic/decode.{DecodeError}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/json.{UnableToDecode, UnexpectedEndOfInput, int, object}
import gleam/list.{reverse}
import gleam/option.{None, Some}
import gleam/string.{concat}
import snippets/rates.{rates}
import snippets/streamed_response.{streamed_response}

pub fn tests() -> TestSuite {
  describe("Responses stream", [
    it("price fully cached input without an ordinary input charge", fn() {
      // Arrange
      let chunks = [
        "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
        "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[],\"usage\":{\"input_tokens\":10,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":10}}}}\n\n",
      ]
      // Act
      let assert Ok(response) = parse_stream(chunks)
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
      |> be_equal(#(Usage(0, 4, 0, 10, 1, 0), microdollars(63)))
      |> or_fail_with(
        "Expected to price fully cached input without an ordinary input charge",
      )
    }),
    it("exclude both cache categories from the ordinary input charge", fn() {
      // Arrange
      let chunks = [
        "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
        "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[],\"usage\":{\"input_tokens\":10,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":4}}}}\n\n",
      ]
      // Act
      let assert Ok(response) = parse_stream(chunks)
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
      |> be_equal(#(Usage(4, 4, 4, 2, 1, 0), microdollars(88)))
      |> or_fail_with(
        "Expected to exclude both cache categories from the ordinary input charge",
      )
    }),
    it(
      "preserve output order across interleaved deltas and every byte boundary",
      fn() {
        // Arrange
        let bytes =
          individual_bytes(
            from_string(
              concat([
                "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
                "data: {\"type\":\"response.in_progress\",\"response\":{\"id\":\"resp\"}}\n\n",
                "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"assistant\",\"content\":[]}}\n\n",
                "data: {\"type\":\"response.content_part.added\"}\n\n",
                "data: {\"type\":\"response.output_text.delta\",\"output_index\":0,\"item_id\":\"m\",\"delta\":\"caf\",\"content_index\":0}\n\n",
                "data: {\"type\":\"response.output_item.added\",\"output_index\":1,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
                "data: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":1,\"item_id\":\"f\",\"delta\":\"{\\\"order\\\":\"}\n\n",
                "data: {\"type\":\"response.output_item.added\",\"output_index\":2,\"item\":{\"id\":\"g\",\"type\":\"function_call\",\"call_id\":\"search\",\"name\":\"search\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
                "data: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":2,\"item_id\":\"g\",\"delta\":\"{}\"}\n\n",
                "data: {\"type\":\"response.output_text.delta\",\"output_index\":0,\"item_id\":\"m\",\"delta\":\"é\",\"content_index\":0}\n\n",
                "data: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":1,\"item_id\":\"f\",\"delta\":\"5}\"}\n\n",
                "data: {\"type\":\"response.output_item.done\",\"output_index\":2,\"item\":{\"id\":\"g\",\"type\":\"function_call\",\"call_id\":\"search\",\"name\":\"search\",\"arguments\":\"{}\",\"status\":\"completed\"}}\n\n",
                "data: {\"type\":\"response.output_item.done\",\"output_index\":1,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"{\\\"order\\\":5}\",\"status\":\"completed\"}}\n\n",
                "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"completed\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"café\"}]}}\n\n",
                "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"id\":\"m\",\"type\":\"message\",\"status\":\"completed\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"café\"}]},{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"{\\\"order\\\":5}\",\"status\":\"completed\"},{\"id\":\"g\",\"type\":\"function_call\",\"call_id\":\"search\",\"name\":\"search\",\"arguments\":\"{}\",\"status\":\"completed\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
              ]),
            ),
            [],
          )

        // Act
        let actual = streamed_response(bytes, new_subject())

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(ModelResponse(
            "resp",
            [
              AssistantText("café"),
              ToolUse("lookup", "get_order", object([#("order", int(5))])),
              ToolUse("search", "search", object([])),
            ],
            ToolUseRequested,
            Usage(4, 4, 1, 2, 1, 2),
            None,
            None,
          )),
        )
        |> or_fail_with(
          "Expected the operation to preserve output order across interleaved deltas and every byte boundary",
        )
      },
    ),
    it(
      "send unchecked fragments privately using the call ID instead of the item ID",
      fn() {
        // Arrange
        let subject = new_subject()
        let assert Ok(_) =
          streamed_response(
            [
              from_string(
                concat([
                  "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
                  "data: {\"type\":\"response.in_progress\",\"response\":{\"id\":\"resp\"}}\n\n",
                  "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"assistant\",\"content\":[]}}\n\n",
                  "data: {\"type\":\"response.content_part.added\"}\n\n",
                  "data: {\"type\":\"response.output_text.delta\",\"output_index\":0,\"item_id\":\"m\",\"delta\":\"caf\",\"content_index\":0}\n\n",
                  "data: {\"type\":\"response.output_item.added\",\"output_index\":1,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
                  "data: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":1,\"item_id\":\"f\",\"delta\":\"{\\\"order\\\":\"}\n\n",
                  "data: {\"type\":\"response.output_item.added\",\"output_index\":2,\"item\":{\"id\":\"g\",\"type\":\"function_call\",\"call_id\":\"search\",\"name\":\"search\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
                  "data: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":2,\"item_id\":\"g\",\"delta\":\"{}\"}\n\n",
                  "data: {\"type\":\"response.output_text.delta\",\"output_index\":0,\"item_id\":\"m\",\"delta\":\"é\",\"content_index\":0}\n\n",
                  "data: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":1,\"item_id\":\"f\",\"delta\":\"5}\"}\n\n",
                  "data: {\"type\":\"response.output_item.done\",\"output_index\":2,\"item\":{\"id\":\"g\",\"type\":\"function_call\",\"call_id\":\"search\",\"name\":\"search\",\"arguments\":\"{}\",\"status\":\"completed\"}}\n\n",
                  "data: {\"type\":\"response.output_item.done\",\"output_index\":1,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"{\\\"order\\\":5}\",\"status\":\"completed\"}}\n\n",
                  "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"completed\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"café\"}]}}\n\n",
                  "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"id\":\"m\",\"type\":\"message\",\"status\":\"completed\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"café\"}]},{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"{\\\"order\\\":5}\",\"status\":\"completed\"},{\"id\":\"g\",\"type\":\"function_call\",\"call_id\":\"search\",\"name\":\"search\",\"arguments\":\"{}\",\"status\":\"completed\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
                ]),
              ),
            ],
            subject,
          )

        // Act
        let actual = get_all_signals(subject)

        // Assert
        actual
        |> should
        |> be_equal([
          TextDelta("caf"),
          ToolInputDelta("lookup", "{\"order\":"),
          ToolInputDelta("search", "{}"),
          TextDelta("é"),
          ToolInputDelta("lookup", "5}"),
        ])
        |> or_fail_with(
          "Expected the operation to send unchecked fragments privately using the call ID instead of the item ID",
        )
      },
    ),
    it("accept a matching explicit event name", fn() {
      // Act
      let actual =
        parse_stream([
          "event: response.created\ndata: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"assistant\",\"content\":[]}}\n\n",
          "data: {\"type\":\"response.output_text.delta\",\"output_index\":0,\"item_id\":\"m\",\"delta\":\"café\",\"content_index\":0}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"id\":\"m\",\"type\":\"message\",\"status\":\"completed\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"café\"}]}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelResponse(
          "resp",
          [AssistantText("café")],
          EndOfTurn,
          Usage(4, 4, 1, 2, 1, 0),
          None,
          None,
        )),
      )
      |> or_fail_with(
        "Expected the operation to accept a matching explicit event name",
      )
    }),
    it("accept a completed response without cache details", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"assistant\",\"content\":[]}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"id\":\"m\",\"type\":\"message\",\"status\":\"completed\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"café\"}]}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelResponse(
          "resp",
          [AssistantText("café")],
          EndOfTurn,
          Usage(7, 4, 0, 0, 1, 0),
          None,
          None,
        )),
      )
      |> or_fail_with(
        "Expected the operation to accept a completed response without cache details",
      )
    }),
    it("honor a refusal and suppress any accompanying call", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"assistant\",\"content\":[]}}\n\n",
          "data: {\"type\":\"response.refusal.delta\",\"output_index\":0,\"item_id\":\"m\",\"delta\":\"No\",\"content_index\":0}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":1,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"id\":\"m\",\"type\":\"message\",\"status\":\"completed\",\"role\":\"assistant\",\"content\":[{\"type\":\"refusal\",\"refusal\":\"No\"}]},{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"{\\\"order\\\":5}\",\"status\":\"completed\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelResponse(
          "resp",
          [AssistantText("No")],
          ModelRefused,
          Usage(4, 4, 1, 2, 1, 0),
          None,
          None,
        )),
      )
      |> or_fail_with(
        "Expected the operation to honor a refusal and suppress any accompanying call",
      )
    }),
    it(
      "retain text but withhold valid looking calls after max_output_tokens",
      fn() {
        // Act
        let actual =
          parse_stream([
            "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
            "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"assistant\",\"content\":[]}}\n\n",
            "data: {\"type\":\"response.output_item.added\",\"output_index\":1,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
            "data: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":1,\"item_id\":\"f\",\"delta\":\"{\\\"order\\\":5}\"}\n\n",
            "data: {\"type\":\"response.incomplete\",\"response\":{\"id\":\"resp\",\"status\":\"incomplete\",\"output\":[{\"id\":\"m\",\"type\":\"message\",\"status\":\"completed\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"café\"}]},{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"{\\\"order\\\":5}\",\"status\":\"incomplete\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}},\"incomplete_details\":{\"reason\":\"max_output_tokens\"}}}\n\n",
          ])

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(ModelResponse(
            "resp",
            [AssistantText("café")],
            OutputTokensReached,
            Usage(4, 4, 1, 2, 1, 0),
            None,
            None,
          )),
        )
        |> or_fail_with(
          "Expected the operation to retain text but withhold valid looking calls after max_output_tokens",
        )
      },
    ),
    it(
      "retain text but withhold valid looking calls after content_filter",
      fn() {
        // Act
        let actual =
          parse_stream([
            "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
            "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"assistant\",\"content\":[]}}\n\n",
            "data: {\"type\":\"response.output_item.added\",\"output_index\":1,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
            "data: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":1,\"item_id\":\"f\",\"delta\":\"{\\\"order\\\":5}\"}\n\n",
            "data: {\"type\":\"response.incomplete\",\"response\":{\"id\":\"resp\",\"status\":\"incomplete\",\"output\":[{\"id\":\"m\",\"type\":\"message\",\"status\":\"completed\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"café\"}]},{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"{\\\"order\\\":5}\",\"status\":\"incomplete\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}},\"incomplete_details\":{\"reason\":\"content_filter\"}}}\n\n",
          ])

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(ModelResponse(
            "resp",
            [AssistantText("café")],
            ModelRefused,
            Usage(4, 4, 1, 2, 1, 0),
            None,
            None,
          )),
        )
        |> or_fail_with(
          "Expected the operation to retain text but withhold valid looking calls after content_filter",
        )
      },
    ),
    it("retain text but withhold valid looking calls after steered", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"assistant\",\"content\":[]}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":1,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
          "data: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":1,\"item_id\":\"f\",\"delta\":\"{\\\"order\\\":5}\"}\n\n",
          "data: {\"type\":\"response.incomplete\",\"response\":{\"id\":\"resp\",\"status\":\"incomplete\",\"output\":[{\"id\":\"m\",\"type\":\"message\",\"status\":\"completed\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"café\"}]},{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"{\\\"order\\\":5}\",\"status\":\"incomplete\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}},\"incomplete_details\":{\"reason\":\"steered\"}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelResponse(
          "resp",
          [AssistantText("café")],
          ResponseIncomplete(Some("steered")),
          Usage(4, 4, 1, 2, 1, 0),
          None,
          None,
        )),
      )
      |> or_fail_with(
        "Expected the operation to retain text but withhold valid looking calls after steered",
      )
    }),
    it(
      "retain text but withhold valid looking calls after an unspecified interruption",
      fn() {
        // Act
        let actual =
          parse_stream([
            "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
            "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"assistant\",\"content\":[]}}\n\n",
            "data: {\"type\":\"response.output_item.added\",\"output_index\":1,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
            "data: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":1,\"item_id\":\"f\",\"delta\":\"{\\\"order\\\":5}\"}\n\n",
            "data: {\"type\":\"response.incomplete\",\"response\":{\"id\":\"resp\",\"status\":\"incomplete\",\"output\":[{\"id\":\"m\",\"type\":\"message\",\"status\":\"completed\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"café\"}]},{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"{\\\"order\\\":5}\",\"status\":\"incomplete\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}},\"incomplete_details\":{\"reason\":null}}}\n\n",
          ])

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(ModelResponse(
            "resp",
            [AssistantText("café")],
            ResponseIncomplete(None),
            Usage(4, 4, 1, 2, 1, 0),
            None,
            None,
          )),
        )
        |> or_fail_with(
          "Expected the operation to retain text but withhold valid looking calls after an unspecified interruption",
        )
      },
    ),
    it("retain the failing response ID and private cause", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
          "data: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":0,\"item_id\":\"f\",\"delta\":\"{\"}\n\n",
          "data: {\"type\":\"response.failed\",\"response\":{\"id\":\"resp\",\"status\":\"failed\",\"error\":{\"code\":\"server_error\",\"message\":\"private\"}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseFailed("resp", "server_error", "private")))
      |> or_fail_with(
        "Expected the operation to retain the failing response ID and private cause",
      )
    }),
    it("route an early rate error to the provider gate", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"error\",\"code\":\"rate_limit_exceeded\",\"message\":\"busy\"}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(RateLimited(None)))
      |> or_fail_with(
        "Expected the operation to route an early rate error to the provider gate",
      )
    }),
    it("preserve an early provider error without a code", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"error\",\"code\":null,\"message\":\"unknown\"}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamRejected("", "unknown")))
      |> or_fail_with(
        "Expected the operation to preserve an early provider error without a code",
      )
    }),
    it("reject an unfinished stream even with complete arguments", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
          "data: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":0,\"item_id\":\"f\",\"delta\":\"{\\\"order\\\":5}\"}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamBroken("Missing terminal event")))
      |> or_fail_with(
        "Expected the operation to reject an unfinished stream even with complete arguments",
      )
    }),
    it("reject contradictory event names", fn() {
      // Act
      let actual =
        parse_stream([
          "event: response.completed\ndata: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(ResponseUnreadable("Event name does not match its payload")),
      )
      |> or_fail_with(
        "Expected the operation to reject contradictory event names",
      )
    }),
    it("refuse an unknown event kind", fn() {
      // Act
      let actual = parse_stream(["data: {\"type\":\"response.unknown\"}\n\n"])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          InvalidProviderData(
            UnableToDecode([DecodeError("supported response event", "Dict", [])]),
          ),
        ),
      )
      |> or_fail_with("Expected the operation to refuse an unknown event kind")
    }),
    it("require a response identity", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"\"}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Missing response ID")))
      |> or_fail_with("Expected the operation to require a response identity")
    }),
    it("reject a second response start", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Duplicate response start")))
      |> or_fail_with(
        "Expected the operation to reject a second response start",
      )
    }),
    it("refuse item events without a response", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"assistant\",\"content\":[]}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Missing response start")))
      |> or_fail_with(
        "Expected the operation to refuse item events without a response",
      )
    }),
    it("reject a different final response identity", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"other\",\"status\":\"completed\",\"output\":[],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Unexpected response identity")))
      |> or_fail_with(
        "Expected the operation to reject a different final response identity",
      )
    }),
    it("reject a mismatched failure identity", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.failed\",\"response\":{\"id\":\"other\",\"status\":\"failed\",\"error\":{\"code\":\"server_error\",\"message\":\"private\"}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Unexpected response identity")))
      |> or_fail_with(
        "Expected the operation to reject a mismatched failure identity",
      )
    }),
    it("refuse a nonfailure status in a failure event", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.failed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"error\":{\"code\":\"server_error\",\"message\":\"private\"}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          InvalidProviderData(
            UnableToDecode([
              DecodeError("failed response", "Dict", ["response"]),
            ]),
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to refuse a nonfailure status in a failure event",
      )
    }),
    it("reject an incomplete disposition disguised as completion", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"incomplete\",\"output\":[],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          InvalidProviderData(
            UnableToDecode([
              DecodeError("matching terminal status", "Dict", ["response"]),
            ]),
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject an incomplete disposition disguised as completion",
      )
    }),
    it("refuse a duplicate output position", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"assistant\",\"content\":[]}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Duplicate output position")))
      |> or_fail_with(
        "Expected the operation to refuse a duplicate output position",
      )
    }),
    it("reject a delta bound to another item", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"assistant\",\"content\":[]}}\n\n",
          "data: {\"type\":\"response.output_text.delta\",\"output_index\":0,\"item_id\":\"wrong\",\"delta\":\"one\",\"content_index\":0}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Delta outside the matching item")))
      |> or_fail_with(
        "Expected the operation to reject a delta bound to another item",
      )
    }),
    it("reject arguments for a message", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"assistant\",\"content\":[]}}\n\n",
          "data: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":0,\"item_id\":\"m\",\"delta\":\"{}\"}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(ResponseUnreadable("Delta for a different output kind")),
      )
      |> or_fail_with(
        "Expected the operation to reject arguments for a message",
      )
    }),
    it("reject closing a different function", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
          "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"id\":\"g\",\"type\":\"function_call\",\"call_id\":\"search\",\"name\":\"search\",\"arguments\":\"{}\",\"status\":\"completed\"}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Unexpected output item closure")))
      |> or_fail_with(
        "Expected the operation to reject closing a different function",
      )
    }),
    it("prevent a tool name change in terminal output", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"changed\",\"arguments\":\"{\\\"order\\\":5}\",\"status\":\"completed\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(ResponseUnreadable("Final output does not match the stream")),
      )
      |> or_fail_with(
        "Expected the operation to prevent a tool name change in terminal output",
      )
    }),
    it("reject a changed argument after closure", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
          "data: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"{\\\"order\\\":5}\",\"status\":\"completed\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"{}\",\"status\":\"completed\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(ResponseUnreadable("Final output does not match the stream")),
      )
      |> or_fail_with(
        "Expected the operation to reject a changed argument after closure",
      )
    }),
    it("reject changed text at the last event", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"assistant\",\"content\":[]}}\n\n",
          "data: {\"type\":\"response.output_text.delta\",\"output_index\":0,\"item_id\":\"m\",\"delta\":\"other\",\"content_index\":0}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"id\":\"m\",\"type\":\"message\",\"status\":\"completed\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"café\"}]}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(ResponseUnreadable("Stream fragments disagree with output")),
      )
      |> or_fail_with(
        "Expected the operation to reject changed text at the last event",
      )
    }),
    it("reject an unobserved output item", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"id\":\"m\",\"type\":\"message\",\"status\":\"completed\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"café\"}]}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(ResponseUnreadable("Missing or ambiguous response item")),
      )
      |> or_fail_with(
        "Expected the operation to reject an unobserved output item",
      )
    }),
    it("refuse a repeated output identity at another position", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"assistant\",\"content\":[]}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":1,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"assistant\",\"content\":[]}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"id\":\"m\",\"type\":\"message\",\"status\":\"completed\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"café\"}]},{\"id\":\"m\",\"type\":\"message\",\"status\":\"completed\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"café\"}]}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(ResponseUnreadable("Missing or ambiguous response item")),
      )
      |> or_fail_with(
        "Expected the operation to refuse a repeated output identity at another position",
      )
    }),
    it("reject more cached tokens than total input", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[],\"usage\":{\"input_tokens\":2,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Invalid token accounting")))
      |> or_fail_with(
        "Expected the operation to reject more cached tokens than total input",
      )
    }),
    it("refuse an incomplete item on a completed turn", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"{\\\"order\\\":5}\",\"status\":\"incomplete\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(ResponseUnreadable("Incomplete or ambiguous response output")),
      )
      |> or_fail_with(
        "Expected the operation to refuse an incomplete item on a completed turn",
      )
    }),
    it("prevent ambiguous repeated call IDs", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":1,\"item\":{\"id\":\"different\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"{\\\"order\\\":5}\",\"status\":\"completed\"},{\"id\":\"different\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"{\\\"order\\\":5}\",\"status\":\"completed\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(ResponseUnreadable("Incomplete or ambiguous response output")),
      )
      |> or_fail_with(
        "Expected the operation to prevent ambiguous repeated call IDs",
      )
    }),
    it("reject nonobject tool arguments", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"[]\",\"status\":\"completed\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          InvalidProviderData(UnableToDecode([DecodeError("Dict", "List", [])])),
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject nonobject tool arguments",
      )
    }),
    it("reject invalid terminal JSON arguments", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"\",\"status\":\"in_progress\"}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"id\":\"f\",\"type\":\"function_call\",\"call_id\":\"lookup\",\"name\":\"get_order\",\"arguments\":\"{\",\"status\":\"completed\"}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidProviderData(UnexpectedEndOfInput)))
      |> or_fail_with(
        "Expected the operation to reject invalid terminal JSON arguments",
      )
    }),
    it("refuse unsupported output items", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"i\",\"type\":\"unknown\"}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          InvalidProviderData(
            UnableToDecode([
              DecodeError("supported output item", "Dict", ["item"]),
            ]),
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to refuse unsupported output items",
      )
    }),
    it("reject a forged system message", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"system\",\"content\":[]}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          InvalidProviderData(
            UnableToDecode([
              DecodeError("assistant output role", "Dict", ["item"]),
            ]),
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject a forged system message",
      )
    }),
    it("refuse unrecognized content in a message", fn() {
      // Act
      let actual =
        parse_stream([
          "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
          "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"assistant\",\"content\":[]}}\n\n",
          "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"id\":\"m\",\"type\":\"message\",\"status\":\"completed\",\"role\":\"assistant\",\"content\":[{\"type\":\"unknown\"}]}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4,\"input_tokens_details\":{\"cached_tokens\":2,\"cache_write_tokens\":1}}}}\n\n",
        ])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          InvalidProviderData(
            UnableToDecode([
              DecodeError("supported output content", "Dict", [
                "response",
                "output",
                "0",
                "content",
                "0",
              ]),
            ]),
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to refuse unrecognized content in a message",
      )
    }),
  ])
}

fn parse_stream(
  frames: List(String),
) -> Result(ModelResponse, ProviderFailure) {
  streamed_response([from_string(concat(frames))], new_subject())
}

fn individual_bytes(
  bytes: BitArray,
  previous: List(BitArray),
) -> List(BitArray) {
  case bytes {
    <<byte, rest:bits>> -> individual_bytes(rest, [<<byte>>, ..previous])
    _ -> reverse(previous)
  }
}

fn get_all_signals(subject: Subject(ModelEvent)) -> List(ModelEvent) {
  send(subject, TextDelta("end of fixture"))
  get_signals(subject, [])
}

fn get_signals(
  subject: Subject(ModelEvent),
  values: List(ModelEvent),
) -> List(ModelEvent) {
  case receive_forever(subject) {
    TextDelta("end of fixture") -> reverse(values)
    value -> get_signals(subject, [value, ..values])
  }
}
