# Getting started with Dream Agent

[Usage](#usage) · [Examples](#examples)

## Usage

One dollar is 1,000,000 microdollars. Add charges before converting. The sample conversion counts whole credits and discards a partial credit by integer division. Supply a different function to choose different rounding. Persist the original amount alongside the converted result for audit.

## Examples

### Combine dollar and cent amounts <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/total.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/money.{add_cost, cents, dollars, format_dollars}

pub fn total() -> String {
  dollars(1) |> add_cost(cents(25)) |> format_dollars()
  // -> "$1.25"
}
```

### Save the exact count <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/exact.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/money.{microdollars, microdollars_to_int}

pub fn exact() -> Int {
  microdollars(1250) |> microdollars_to_int()
  // -> 1250
}
```

### Convert once after adding charges <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/credits.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
import dream_agent/money.{
  type ConvertedCost, type Microdollars, apply_conversion, conversion,
  microdollars, microdollars_to_int,
}

pub fn credits() -> ConvertedCost {
  let rate =
    conversion(unit: "credits", version: "2026-11", convert: cost_to_credits)
  apply_conversion(microdollars(25_000), rate)
  // -> ConvertedCost(2, "credits", "2026-11")
}

fn cost_to_credits(cost: Microdollars) -> Int {
  microdollars_to_int(cost) / 10_000
}
```
