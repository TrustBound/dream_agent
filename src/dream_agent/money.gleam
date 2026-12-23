//// Keep dollar amounts exact until the caller chooses a conversion.
//// One dollar is one million microdollars. No calculation uses a float.

import gleam/int.{absolute_value, to_string}
import gleam/string.{drop_end, pad_start}

/// An exact amount in millionths of a US dollar.
pub opaque type Microdollars {
  /// The signed count of microdollars.
  Microdollars(amount: Int)
}

/// A caller's unit, version and rounding function.
pub type Conversion {
  /// The version identifies the exact conversion used for a charge.
  Conversion(unit: String, version: String, convert: fn(Microdollars) -> Int)
}

/// A value for display or invoicing outside the cost ledger.
pub type ConvertedCost {
  /// Keep the unit and conversion version with the amount.
  ConvertedCost(amount: Int, unit: String, version: String)
}

/// Make an exact amount from its integer representation.
///
/// ### Save the exact count <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/exact.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/money.{microdollars, microdollars_to_int}
///
/// pub fn exact() -> Int {
///   microdollars(1250) |> microdollars_to_int()
///   // -> 1250
/// }
/// ```
pub fn microdollars(amount: Int) -> Microdollars {
  Microdollars(amount)
}

/// Convert whole dollars without rounding.
///
/// ### Combine dollar and cent amounts <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/total.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/money.{add_cost, cents, dollars, format_dollars}
///
/// pub fn total() -> String {
///   dollars(1) |> add_cost(cents(25)) |> format_dollars()
///   // -> "$1.25"
/// }
/// ```
pub fn dollars(amount: Int) -> Microdollars {
  Microdollars(amount * 1_000_000)
}

/// Convert whole cents without rounding.
///
/// ### Combine dollar and cent amounts <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/total.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/money.{add_cost, cents, dollars, format_dollars}
///
/// pub fn total() -> String {
///   dollars(1) |> add_cost(cents(25)) |> format_dollars()
///   // -> "$1.25"
/// }
/// ```
pub fn cents(amount: Int) -> Microdollars {
  Microdollars(amount * 10_000)
}

/// Read the integer amount for storage or a caller's conversion.
///
/// ### Save the exact count <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/exact.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/money.{microdollars, microdollars_to_int}
///
/// pub fn exact() -> Int {
///   microdollars(1250) |> microdollars_to_int()
///   // -> 1250
/// }
/// ```
pub fn microdollars_to_int(cost: Microdollars) -> Int {
  cost.amount
}

/// Combine two amounts before applying any conversion.
///
/// ### Combine dollar and cent amounts <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/total.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/money.{add_cost, cents, dollars, format_dollars}
///
/// pub fn total() -> String {
///   dollars(1) |> add_cost(cents(25)) |> format_dollars()
///   // -> "$1.25"
/// }
/// ```
pub fn add_cost(first: Microdollars, second: Microdollars) -> Microdollars {
  Microdollars(first.amount + second.amount)
}

/// Show dollars and cents, keeping any additional significant digits.
///
/// ### Combine dollar and cent amounts <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/total.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/money.{add_cost, cents, dollars, format_dollars}
///
/// pub fn total() -> String {
///   dollars(1) |> add_cost(cents(25)) |> format_dollars()
///   // -> "$1.25"
/// }
/// ```
pub fn format_dollars(cost: Microdollars) -> String {
  let amount = absolute_value(cost.amount)
  let whole = to_string(amount / 1_000_000)
  let fraction = amount % 1_000_000
  let digits = pad_start(to_string(fraction), 6, "0")
  format_sign(cost.amount) <> whole <> "." <> trim_zeroes(digits, fraction, 6)
}

/// Describe a named conversion. The function owns rounding and unit choice.
///
/// ### Convert once after adding charges <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/credits.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/money.{
///   type ConvertedCost, type Microdollars, apply_conversion, conversion,
///   microdollars, microdollars_to_int,
/// }
///
/// pub fn credits() -> ConvertedCost {
///   let rate =
///     conversion(unit: "credits", version: "2026-11", convert: cost_to_credits)
///   apply_conversion(microdollars(25_000), rate)
///   // -> ConvertedCost(2, "credits", "2026-11")
/// }
///
/// fn cost_to_credits(cost: Microdollars) -> Int {
///   microdollars_to_int(cost) / 10_000
/// }
/// ```
pub fn conversion(
  unit unit: String,
  version version: String,
  convert convert: fn(Microdollars) -> Int,
) -> Conversion {
  Conversion(unit, version, convert)
}

/// Apply a conversion once and preserve the unit and version on the result.
///
/// ### Convert once after adding charges <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/credits.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/money.{
///   type ConvertedCost, type Microdollars, apply_conversion, conversion,
///   microdollars, microdollars_to_int,
/// }
///
/// pub fn credits() -> ConvertedCost {
///   let rate =
///     conversion(unit: "credits", version: "2026-11", convert: cost_to_credits)
///   apply_conversion(microdollars(25_000), rate)
///   // -> ConvertedCost(2, "credits", "2026-11")
/// }
///
/// fn cost_to_credits(cost: Microdollars) -> Int {
///   microdollars_to_int(cost) / 10_000
/// }
/// ```
pub fn apply_conversion(cost: Microdollars, with: Conversion) -> ConvertedCost {
  ConvertedCost(with.convert(cost), with.unit, with.version)
}

fn format_sign(amount: Int) -> String {
  case amount < 0 {
    True -> "-$"
    False -> "$"
  }
}

fn trim_zeroes(digits: String, fraction: Int, places: Int) -> String {
  case places, fraction % 10 {
    2, _ -> digits
    _, 0 -> trim_zeroes(drop_end(digits, 1), fraction / 10, places - 1)
    _, _ -> digits
  }
}
