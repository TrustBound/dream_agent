//// Decode reset durations exactly, preserving compound units and fractions.
//// No floating-point conversion or rounding of unsupported precision.

import gleam/int.{parse}
import gleam/result.{try}
import gleam/string.{pop_grapheme, split_once}
import gleam/time/duration.{type Duration, nanoseconds}

pub fn parse_interval(value: String) -> Result(Duration, Nil) {
  parse_component(value, "", 0)
}

pub fn parse_count(value: String) -> Result(Int, Nil) {
  case value {
    "+" <> _ | "-" <> _ -> Error(Nil)
    _ -> parse(value)
  }
}

fn parse_component(
  value: String,
  digits: String,
  total: Int,
) -> Result(Duration, Nil) {
  case value {
    "ms" <> rest -> add_part(rest, digits, total, 1_000_000)
    "s" <> rest -> add_part(rest, digits, total, 1_000_000_000)
    "m" <> rest -> add_part(rest, digits, total, 60_000_000_000)
    "h" <> rest -> add_part(rest, digits, total, 3_600_000_000_000)
    "d" <> rest -> add_part(rest, digits, total, 86_400_000_000_000)
    _ -> parse_digit(value, digits, total)
  }
}

fn parse_digit(
  value: String,
  digits: String,
  total: Int,
) -> Result(Duration, Nil) {
  use #(digit, rest) <- try(pop_grapheme(value))
  case digit {
    "0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" | "." ->
      parse_component(rest, digits <> digit, total)
    _ -> Error(Nil)
  }
}

fn add_part(
  rest: String,
  digits: String,
  total: Int,
  scale: Int,
) -> Result(Duration, Nil) {
  use amount <- try(parse_amount(digits, scale))
  case rest {
    "" -> Ok(nanoseconds(total + amount))
    _ -> parse_component(rest, "", total + amount)
  }
}

fn parse_amount(digits: String, scale: Int) -> Result(Int, Nil) {
  case split_once(digits, ".") {
    Error(Nil) -> {
      use amount <- try(parse_count(digits))
      Ok(amount * scale)
    }
    Ok(#(whole, fraction)) -> parse_fraction(whole, fraction, scale)
  }
}

fn parse_fraction(
  whole: String,
  fraction: String,
  scale: Int,
) -> Result(Int, Nil) {
  use count <- try(parse_count(whole))
  use part <- try(parse_count(fraction))
  let factor = get_factor(fraction, 1)
  let scaled = part * scale
  case scaled % factor {
    0 -> Ok(count * scale + scaled / factor)
    _ -> Error(Nil)
  }
}

fn get_factor(fraction: String, factor: Int) -> Int {
  case pop_grapheme(fraction) {
    Ok(#(_, rest)) -> get_factor(rest, factor * 10)
    Error(Nil) -> factor
  }
}
