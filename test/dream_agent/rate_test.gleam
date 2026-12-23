//// Verify provider wire headers against real stream decoders and the public gate.

import dream_agent/anthropic_stream_test.{structured_chunks}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{type ProviderFailure, Overloaded, RateLimited}
import dream_agent/gate.{
  type ProviderKey, type Signal, ProviderKey, RatesReceived,
}
import dream_agent/outcome.{
  type Reason, InvalidAllowance, InvalidRateHeader, ProviderGateStopped,
  RepeatedRateHeader,
}
import dream_agent/provider.{
  type ModelResponse, type RateCounter, type RateObservation, type RateReport,
  type RateSource, type StatedRates, AnthropicRates, ModelResponse, OpenAIRates,
  RateCounter, RateObservation, RateReport, StatedOnly, StatedRates,
}
import dream_errors.{type Error}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{namespace_url, to_string}
import gleam/bit_array.{from_string}
import gleam/erlang/process.{new_subject, receive_forever}
import gleam/list.{map}
import gleam/option.{type Option, None, Some}
import gleam/time/timestamp.{
  from_unix_seconds, from_unix_seconds_and_nanoseconds,
}
import snippets/close_directory.{close_directory}
import snippets/observe_headers.{observe_headers}
import snippets/observed_response.{observed_response}
import snippets/streamed_message.{streamed_message}
import snippets/streamed_response.{streamed_response}
import snippets/turn_directory.{turn_directory}

type Headers =
  List(#(String, String))

pub fn tests() -> TestSuite {
  describe("Provider rate evidence", [
    it(
      "attach a scoped Anthropic snapshot without changing the streamed receipt",
      fn() {
        // Arrange
        let assert Ok(response) =
          streamed_message(
            structured_chunks("re", "ady", "end_turn"),
            new_subject(),
          )

        // Act
        let actual = apply_anthropic(response)

        // Assert
        actual
        |> should
        |> be_equal(Ok(
          ModelResponse(
            ..response,
            rate_observation: Some(anthropic_snapshot()),
          ),
        ))
        |> or_fail_with(
          "Expected the operation to attach a scoped Anthropic snapshot without changing the streamed receipt",
        )
      },
    ),
    it(
      "attach relative OpenAI reset times to the original Responses result",
      fn() {
        // Arrange
        let assert Ok(response) =
          streamed_response(
            map(
              [
                "data: {\"type\":\"response.created\",\"response\":{\"id\":\"resp\"}}\n\n",
                "data: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"m\",\"type\":\"message\",\"status\":\"in_progress\",\"role\":\"assistant\",\"content\":[]}}\n\n",
                "data: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp\",\"status\":\"completed\",\"output\":[{\"id\":\"m\",\"type\":\"message\",\"status\":\"completed\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"café\"}]}],\"usage\":{\"input_tokens\":7,\"output_tokens\":4}}}\n\n",
              ],
              from_string,
            ),
            new_subject(),
          )

        // Act
        let actual = apply_openai(response)

        // Assert
        actual
        |> should
        |> be_equal(Ok(
          ModelResponse(..response, rate_observation: Some(openai_snapshot())),
        ))
        |> or_fail_with(
          "Expected the operation to attach relative OpenAI reset times to the original Responses result",
        )
      },
    ),
    it(
      "report stated settings and provider ceilings together on the right gate",
      fn() {
        // Act
        let actual = signal(AnthropicRates, anthropic_headers())

        // Assert
        actual
        |> should
        |> be_equal(RatesReceived(
          key(),
          RateReport(
            AnthropicRates,
            settings(),
            [#("requests", 60)],
            Some(anthropic_snapshot()),
            None,
          ),
        ))
        |> or_fail_with(
          "Expected the operation to report stated settings and provider ceilings together on the right gate",
        )
      },
    ),
    it("keep a project counter separate from a provider token counter", fn() {
      // Act
      let actual = signal(OpenAIRates, openai_headers())

      // Assert
      actual
      |> should
      |> be_equal(RatesReceived(
        key(),
        RateReport(
          OpenAIRates,
          settings(),
          [#("tokens", 150_000), #("project-tokens", 60_000)],
          Some(openai_snapshot()),
          None,
        ),
      ))
      |> or_fail_with(
        "Expected the operation to keep a project counter separate from a provider token counter",
      )
    }),
    it("report configured rates without a fabricated remaining count", fn() {
      // Act
      let actual =
        signal(StatedOnly, [#("x-ratelimit-remaining-requests", "7")])

      // Assert
      actual
      |> should
      |> be_equal(RatesReceived(
        key(),
        RateReport(StatedOnly, settings(), [], None, None),
      ))
      |> or_fail_with(
        "Expected the operation to report configured rates without a fabricated remaining count",
      )
    }),
    it("preserve stated settings when an adapter returns no rate headers", fn() {
      // Act
      let actual = signal(OpenAIRates, [])

      // Assert
      actual
      |> should
      |> be_equal(RatesReceived(
        key(),
        RateReport(OpenAIRates, settings(), [], None, None),
      ))
      |> or_fail_with(
        "Expected the operation to preserve stated settings when an adapter returns no rate headers",
      )
    }),
    it("preserve a zero setting separately from an absent setting", fn() {
      // Arrange
      let stated = StatedRates(Some(0), None)

      // Act
      let actual = observe(AnthropicRates, [], stated)

      // Assert
      actual
      |> should
      |> be_equal(Ok(RateReport(AnthropicRates, stated, [], None, None)))
      |> or_fail_with(
        "Expected the operation to preserve a zero setting separately from an absent setting",
      )
    }),
    it("reject negative request settings", fn() {
      // Act
      let actual = observe(StatedOnly, [], StatedRates(Some(-1), None))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(InvalidAllowance)))
      |> or_fail_with(
        "Expected the operation to reject negative request settings",
      )
    }),
    it("reject negative token settings", fn() {
      // Act
      let actual = observe(StatedOnly, [], StatedRates(None, Some(-1)))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(InvalidAllowance)))
      |> or_fail_with(
        "Expected the operation to reject negative token settings",
      )
    }),
    it(
      "attach the precise millisecond hint to an actual OpenAI rate failure",
      fn() {
        // Arrange
        let failure =
          streamed_response(
            map(
              [
                "data: {\"type\":\"error\",\"code\":\"rate_limit_exceeded\",\"message\":\"busy\"}\n\n",
              ],
              from_string,
            ),
            new_subject(),
          )
        let assert Ok(report) =
          observe(
            OpenAIRates,
            [#("Retry-After", "2"), #("retry-after-ms", "1250")],
            settings(),
          )

        // Act
        let actual = observed_response(failure, report)

        // Assert
        actual
        |> should
        |> be_equal(Error(RateLimited(Some(1250))))
        |> or_fail_with(
          "Expected the operation to attach the precise millisecond hint to an actual OpenAI rate failure",
        )
      },
    ),
    it("convert Retry-After seconds on a Messages rate failure", fn() {
      // Arrange
      let failure =
        streamed_message(
          [
            from_string(
              "event: error\ndata: {\"type\":\"error\",\"error\":{\"type\":\"rate_limit_error\",\"message\":\"busy\"}}\n\n",
            ),
          ],
          new_subject(),
        )
      let assert Ok(report) =
        observe(AnthropicRates, [#("RETRY-AFTER", " 7 ")], settings())

      // Act
      let actual = observed_response(failure, report)

      // Assert
      actual
      |> should
      |> be_equal(Error(RateLimited(Some(7000))))
      |> or_fail_with(
        "Expected the operation to convert Retry-After seconds on a Messages rate failure",
      )
    }),
    it("compute HTTP date advice against the actual observation", fn() {
      // Act
      let actual = delay([#("retry-after", "Thu, 01 Jan 1970 00:00:16 GMT")])

      // Assert
      actual
      |> should
      |> be_equal(Some(6000))
      |> or_fail_with(
        "Expected the operation to compute HTTP date advice against the actual observation",
      )
    }),
    it("preserve an elapsed HTTP date as an expired pause", fn() {
      // Act
      let actual = delay([#("Retry-After", "Thu, 01 Jan 1970 00:00:04 GMT")])

      // Assert
      actual
      |> should
      |> be_equal(Some(0))
      |> or_fail_with(
        "Expected the operation to preserve an elapsed HTTP date as an expired pause",
      )
    }),
    it("never convert a reset alone into retry advice", fn() {
      // Act
      let actual = delay(openai_headers())

      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with(
        "Expected the operation to never convert a reset alone into retry advice",
      )
    }),
    it("preserve a delay already attached by the adapter", fn() {
      // Arrange
      let assert Ok(report) =
        observe(OpenAIRates, [#("retry-after", "2")], settings())

      // Act
      let actual = observed_response(Error(RateLimited(Some(34))), report)

      // Assert
      actual
      |> should
      |> be_equal(Error(RateLimited(Some(34))))
      |> or_fail_with(
        "Expected the operation to preserve a delay already attached by the adapter",
      )
    }),
    it("leave unrelated provider failures unchanged", fn() {
      // Arrange
      let assert Ok(report) =
        observe(StatedOnly, [#("retry-after", "3")], settings())

      // Act
      let actual = observed_response(Error(Overloaded), report)

      // Assert
      actual
      |> should
      |> be_equal(Error(Overloaded))
      |> or_fail_with(
        "Expected the operation to leave unrelated provider failures unchanged",
      )
    }),
    it("reject repeated remaining counters without exposing their values", fn() {
      // Arrange
      let headers = [
        #("X-RateLimit-Remaining-Tokens", "4"),
        #("x-ratelimit-remaining-tokens", "3"),
      ]

      // Act
      let actual = observe(OpenAIRates, headers, settings())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          problem(RepeatedRateHeader(
            to_string(namespace_url),
            "x-ratelimit-remaining-tokens",
          )),
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject repeated remaining counters without exposing their values",
      )
    }),
    it("keep a stopped gate distinct from a malformed counter", fn() {
      // Act
      let actual = closed()

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ProviderGateStopped)))
      |> or_fail_with(
        "Expected the operation to keep a stopped gate distinct from a malformed counter",
      )
    }),
    it("decode compound intervals without rounding", fn() {
      // Act
      let actual =
        signal(OpenAIRates, [#("x-ratelimit-reset-tokens", "1d2h3m4.5s25ms")])

      // Assert
      actual
      |> should
      |> be_equal(RatesReceived(
        key(),
        RateReport(
          OpenAIRates,
          settings(),
          [],
          Some(
            snapshot([
              RateCounter(
                "tokens",
                None,
                Some(from_unix_seconds_and_nanoseconds(93_794, 525_000_000)),
              ),
            ]),
          ),
          None,
        ),
      ))
      |> or_fail_with(
        "Expected the operation to decode compound intervals without rounding",
      )
    }),
    it("reject a negative remaining count", fn() {
      // Act
      let actual =
        observe(
          OpenAIRates,
          [#("x-ratelimit-remaining-requests", "-9")],
          settings(),
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          problem(InvalidRateHeader(
            to_string(namespace_url),
            "x-ratelimit-remaining-requests",
          )),
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject a negative remaining count",
      )
    }),
    it("reject a malformed token ceiling", fn() {
      // Act
      let actual =
        observe(
          AnthropicRates,
          [#("anthropic-ratelimit-input-tokens-limit", "private")],
          settings(),
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          problem(InvalidRateHeader(
            to_string(namespace_url),
            "anthropic-ratelimit-input-tokens-limit",
          )),
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject a malformed token ceiling",
      )
    }),
    it("reject a relative date for Messages", fn() {
      // Act
      let actual =
        observe(
          AnthropicRates,
          [#("anthropic-ratelimit-requests-reset", "12s")],
          settings(),
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          problem(InvalidRateHeader(
            to_string(namespace_url),
            "anthropic-ratelimit-requests-reset",
          )),
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject a relative date for Messages",
      )
    }),
    it("reject a unknown duration unit", fn() {
      // Act
      let actual =
        observe(
          OpenAIRates,
          [#("x-ratelimit-reset-requests", "12x")],
          settings(),
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          problem(InvalidRateHeader(
            to_string(namespace_url),
            "x-ratelimit-reset-requests",
          )),
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject a unknown duration unit",
      )
    }),
    it("reject a unitless duration", fn() {
      // Act
      let actual =
        observe(OpenAIRates, [#("x-ratelimit-reset-tokens", "6")], settings())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          problem(InvalidRateHeader(
            to_string(namespace_url),
            "x-ratelimit-reset-tokens",
          )),
        ),
      )
      |> or_fail_with("Expected the operation to reject a unitless duration")
    }),
    it("reject a fractional nanosecond that cannot be represented", fn() {
      // Act
      let actual =
        observe(
          OpenAIRates,
          [#("x-ratelimit-reset-tokens", "0.0000000001s")],
          settings(),
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          problem(InvalidRateHeader(
            to_string(namespace_url),
            "x-ratelimit-reset-tokens",
          )),
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject a fractional nanosecond that cannot be represented",
      )
    }),
    it("reject a second decimal point", fn() {
      // Act
      let actual =
        observe(
          OpenAIRates,
          [#("x-ratelimit-reset-tokens", "7.0.8s")],
          settings(),
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          problem(InvalidRateHeader(
            to_string(namespace_url),
            "x-ratelimit-reset-tokens",
          )),
        ),
      )
      |> or_fail_with("Expected the operation to reject a second decimal point")
    }),
    it("reject a malformed Retry-After date", fn() {
      // Act
      let actual = observe(StatedOnly, [#("retry-after", "later")], settings())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          problem(InvalidRateHeader(to_string(namespace_url), "retry-after")),
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject a malformed Retry-After date",
      )
    }),
    it("reject a malformed millisecond hint", fn() {
      // Act
      let actual =
        observe(OpenAIRates, [#("retry-after-ms", "NaN")], settings())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          problem(InvalidRateHeader(to_string(namespace_url), "retry-after-ms")),
        ),
      )
      |> or_fail_with(
        "Expected the operation to reject a malformed millisecond hint",
      )
    }),
  ])
}

fn key() -> ProviderKey {
  ProviderKey(namespace_url)
}

fn settings() -> StatedRates {
  StatedRates(Some(12), Some(700))
}

fn problem(reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, reason))
}

fn snapshot(counters: List(RateCounter)) -> RateObservation {
  RateObservation(to_string(namespace_url), from_unix_seconds(10), counters)
}

fn anthropic_snapshot() -> RateObservation {
  snapshot([
    RateCounter("requests", Some(0), Some(from_unix_seconds(17))),
    RateCounter("tokens", Some(1000), None),
    RateCounter("input-tokens", None, Some(from_unix_seconds(19))),
    RateCounter("output-tokens", Some(3000), None),
  ])
}

fn openai_snapshot() -> RateObservation {
  snapshot([
    RateCounter("requests", Some(59), Some(from_unix_seconds(11))),
    RateCounter("tokens", Some(149_984), Some(from_unix_seconds(370))),
    RateCounter("project-tokens", Some(30_000), Some(from_unix_seconds(13))),
  ])
}

fn anthropic_headers() -> Headers {
  [
    #("Anthropic-RateLimit-Requests-Limit", "60"),
    #("anthropic-ratelimit-requests-remaining", "0"),
    #("anthropic-ratelimit-requests-reset", "1970-01-01T00:00:17Z"),
    #("anthropic-ratelimit-tokens-remaining", "1000"),
    #("anthropic-ratelimit-input-tokens-reset", "1970-01-01T00:00:19+00:00"),
    #("anthropic-ratelimit-output-tokens-remaining", "3000"),
    #("x-ratelimit-remaining-tokens", "wrong profile"),
    #("authorization", "not part of the report"),
  ]
}

fn openai_headers() -> Headers {
  [
    #("X-RateLimit-Remaining-Requests", "59"),
    #("x-ratelimit-reset-requests", "1s"),
    #("x-ratelimit-limit-tokens", "150000"),
    #("x-ratelimit-remaining-tokens", "149984"),
    #("x-ratelimit-reset-tokens", "6m0s"),
    #("x-ratelimit-limit-project-tokens", "60000"),
    #("x-ratelimit-remaining-project-tokens", "30000"),
    #("x-ratelimit-reset-project-tokens", "3s"),
    #("anthropic-ratelimit-requests-limit", "other"),
  ]
}

fn observe(
  source: RateSource,
  headers: Headers,
  stated: StatedRates,
) -> Result(RateReport, Error(AgentError)) {
  let #(gates, loaded) = turn_directory([key()], key(), new_subject())
  let assert Ok(gate) = loaded
  let result =
    observe_headers(headers, gate, source, stated, from_unix_seconds(10))
  close_directory(gates)
  result
}

fn closed() -> Result(RateReport, Error(AgentError)) {
  let #(gates, loaded) = turn_directory([key()], key(), new_subject())
  let assert Ok(gate) = loaded
  close_directory(gates)
  observe_headers([], gate, StatedOnly, settings(), from_unix_seconds(10))
}

fn signal(source: RateSource, headers: Headers) -> Signal {
  let signals = new_subject()
  let #(gates, loaded) = turn_directory([key()], key(), signals)
  let assert Ok(gate) = loaded
  let assert Ok(_) =
    observe_headers(headers, gate, source, settings(), from_unix_seconds(10))
  close_directory(gates)
  receive_forever(signals)
}

fn apply_anthropic(
  response: ModelResponse,
) -> Result(ModelResponse, ProviderFailure) {
  let assert Ok(report) =
    observe(AnthropicRates, anthropic_headers(), settings())
  observed_response(Ok(response), report)
}

fn apply_openai(
  response: ModelResponse,
) -> Result(ModelResponse, ProviderFailure) {
  let assert Ok(report) = observe(OpenAIRates, openai_headers(), settings())
  observed_response(Ok(response), report)
}

fn delay(headers: Headers) -> Option(Int) {
  let assert Ok(report) = observe(OpenAIRates, headers, settings())
  report.retry_after_milliseconds
}
