//// Bind recognized headers to the gate's own quota identity. Provider resets
//// describe counters. Only Retry-After contributes a retry duration.

import dream_agent/error.{type AgentError}
import dream_agent/internal/provider/interval.{parse_count, parse_interval}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/outcome.{
  InvalidAllowance, InvalidRateHeader, RepeatedRateHeader,
}
import dream_agent/provider.{
  type RateCounter, type RateReport, type RateSource, type StatedRates,
  AnthropicRates, OpenAIRates, RateCounter, RateObservation, RateReport,
  StatedOnly,
}
import dream_errors.{type Error}
import gleam/int.{max}
import gleam/list.{filter_map, map, reverse, try_fold}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}
import gleam/string.{lowercase, trim}
import gleam/time/duration.{to_milliseconds}
import gleam/time/timestamp.{
  type Timestamp, add, difference, from_unix_seconds, parse_http_date,
  parse_rfc3339,
}

type Input {
  Input(
    source: RateSource,
    scope: String,
    observed: Timestamp,
    fields: List(#(String, String)),
  )
}

type Counters {
  Counters(limits: List(#(String, Int)), readings: List(RateCounter))
}

pub fn parse_headers(
  headers: List(#(String, String)),
  source: RateSource,
  scope: String,
  observed: Timestamp,
  stated: StatedRates,
) -> Result(RateReport, Error(AgentError)) {
  use _ <- try(validate_rates(stated))
  let input = Input(source, scope, observed, map(headers, format_field))
  use delay <- try(parse_retry(input))
  let empty = Counters([], [])
  // Each unit uses the same immutable response and observation time.
  use counters <- try(
    try_fold(get_units(source), empty, fn(counters, unit) {
      add_counter(counters, unit, input)
    }),
  )
  let snapshot = case counters.readings {
    [] -> None
    readings -> Some(RateObservation(scope, observed, reverse(readings)))
  }
  Ok(RateReport(source, stated, reverse(counters.limits), snapshot, delay))
}

fn validate_rates(stated: StatedRates) -> Result(Nil, Error(AgentError)) {
  case stated.requests_per_minute, stated.tokens_per_minute {
    Some(amount), _ if amount < 0 -> Error(create_error(InvalidAllowance))
    _, Some(amount) if amount < 0 -> Error(create_error(InvalidAllowance))
    _, _ -> Ok(Nil)
  }
}

fn format_field(header: #(String, String)) -> #(String, String) {
  #(lowercase(header.0), trim(header.1))
}

fn get_units(source: RateSource) -> List(String) {
  case source {
    AnthropicRates -> ["requests", "tokens", "input-tokens", "output-tokens"]
    OpenAIRates -> ["requests", "tokens", "project-tokens"]
    StatedOnly -> []
  }
}

fn add_counter(
  counters: Counters,
  unit: String,
  input: Input,
) -> Result(Counters, Error(AgentError)) {
  use limit <- try(parse_field(
    input,
    get_name(input.source, unit, "limit"),
    parse_count,
  ))
  use remaining <- try(parse_field(
    input,
    get_name(input.source, unit, "remaining"),
    parse_count,
  ))
  // The reset parser depends on this response's clock and wire format.
  use reset <- try(
    parse_field(input, get_name(input.source, unit, "reset"), parse_reset(
      _,
      input,
    )),
  )
  let limits = case limit {
    Some(value) -> [#(unit, value), ..counters.limits]
    None -> counters.limits
  }
  Ok(set_readings(limits, counters.readings, unit, remaining, reset))
}

fn set_readings(
  limits: List(#(String, Int)),
  prior: List(RateCounter),
  unit: String,
  remaining: Option(Int),
  reset: Option(Timestamp),
) -> Counters {
  let readings = case remaining, reset {
    None, None -> prior
    _, _ -> [RateCounter(unit, remaining, reset), ..prior]
  }
  Counters(limits, readings)
}

fn get_name(source: RateSource, unit: String, part: String) -> String {
  case source {
    AnthropicRates -> "anthropic-ratelimit-" <> unit <> "-" <> part
    _ -> "x-ratelimit-" <> part <> "-" <> unit
  }
}

fn parse_reset(value: String, input: Input) -> Result(Timestamp, Nil) {
  case input.source {
    AnthropicRates -> parse_rfc3339(value)
    _ -> {
      use duration <- try(parse_interval(value))
      Ok(add(input.observed, duration))
    }
  }
}

fn parse_retry(input: Input) -> Result(Option(Int), Error(AgentError)) {
  case input.source {
    OpenAIRates -> parse_openai_delay(input)
    _ -> parse_standard_delay(input)
  }
}

fn parse_openai_delay(input: Input) -> Result(Option(Int), Error(AgentError)) {
  use delay <- try(parse_field(input, "retry-after-ms", parse_count))
  case delay {
    Some(_) -> Ok(delay)
    None -> parse_standard_delay(input)
  }
}

fn parse_standard_delay(
  input: Input,
) -> Result(Option(Int), Error(AgentError)) {
  // The HTTP date form uses the observation timestamp of this response.
  parse_field(input, "retry-after", parse_delay(_, input.observed))
}

fn parse_delay(value: String, observed: Timestamp) -> Result(Int, Nil) {
  case parse_count(value) {
    Ok(seconds) -> Ok(seconds * 1000)
    Error(Nil) -> parse_date_delay(value, observed)
  }
}

fn parse_date_delay(value: String, observed: Timestamp) -> Result(Int, Nil) {
  use until <- try(parse_http_date(value))
  let epoch = from_unix_seconds(0)
  let target = to_milliseconds(difference(epoch, until))
  let now = to_milliseconds(difference(epoch, observed))
  Ok(max(0, target - now))
}

fn parse_field(
  input: Input,
  name: String,
  parser: fn(String) -> Result(a, Nil),
) -> Result(Option(a), Error(AgentError)) {
  // Only inspect fields known to this adapter. Raw values never enter errors.
  case filter_map(input.fields, match_field(_, name)) {
    [] -> Ok(None)
    [value] -> parse_value(value, input.scope, name, parser)
    _ -> Error(create_error(RepeatedRateHeader(input.scope, name)))
  }
}

fn match_field(field: #(String, String), name: String) -> Result(String, Nil) {
  case field.0 == name {
    True -> Ok(field.1)
    False -> Error(Nil)
  }
}

fn parse_value(
  value: String,
  scope: String,
  name: String,
  parser: fn(String) -> Result(a, Nil),
) -> Result(Option(a), Error(AgentError)) {
  case parser(value) {
    Ok(parsed) -> Ok(Some(parsed))
    Error(Nil) -> Error(create_error(InvalidRateHeader(scope, name)))
  }
}
