//// Price a usage receipt without consulting an external price source.
//// The caller supplies disjoint token counts and a versioned price table.

import dream_agent/money.{
  type Microdollars, add_cost, microdollars, microdollars_to_int,
}
import gleam/dict.{type Dict, get, insert, new}
import gleam/list.{all}

/// Counts reported for this attempt. Requests and tool uses stay visible
/// separately from the token categories priced here.
pub type Usage {
  /// Count cached tokens separately from ordinary input.
  Usage(
    input_tokens: Int,
    output_tokens: Int,
    cache_write_tokens: Int,
    cache_read_tokens: Int,
    requests: Int,
    tool_uses: Int,
  )
}

/// A price per million tokens in one category.
pub opaque type PerMillion {
  /// The cost of exactly one million tokens.
  PerMillion(Microdollars)
}

/// The four rates for a provider and model.
pub type Price {
  /// Each category uses its own rate, including cache reads and writes.
  Price(
    input: PerMillion,
    output: PerMillion,
    cache_write: PerMillion,
    cache_read: PerMillion,
  )
}

/// An immutable price table identified by a version supplied by the caller.
pub opaque type Prices {
  /// Provider and model form a single lookup key.
  Prices(version: String, entries: Dict(#(String, String), Price))
}

/// The outcome of pricing the token portion of one receipt.
pub type Cost {
  /// Keep the original basis so later table edits cannot rewrite the charge.
  Priced(
    provider: String,
    model: String,
    version: String,
    usage: Usage,
    price: Price,
    amount: Microdollars,
  )
  /// There was no entry for this provider and model. The cost is unknown.
  PriceNotSet(provider: String, model: String, version: String, usage: Usage)
}

/// State a rate without using a floating point price per token.
///
/// ### Configure a versioned price table <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/rates.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/money.{dollars, microdollars}
/// import dream_agent/usage.{type Prices, per_million, price, prices, set_price}
///
/// pub fn rates() -> Prices {
///   prices(version: "catalog-v1")
///   |> set_price(
///     provider: "example",
///     model: "demo",
///     price: price(
///       input: per_million(dollars(3)),
///       output: per_million(dollars(15)),
///       cache_write: per_million(microdollars(3_750_000)),
///       cache_read: per_million(microdollars(300_000)),
///     ),
///   )
/// }
/// ```
pub fn per_million(amount: Microdollars) -> PerMillion {
  PerMillion(amount)
}

/// Supply a rate for each category, including an explicit zero for free tokens.
///
/// ### Configure a versioned price table <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/rates.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/money.{dollars, microdollars}
/// import dream_agent/usage.{type Prices, per_million, price, prices, set_price}
///
/// pub fn rates() -> Prices {
///   prices(version: "catalog-v1")
///   |> set_price(
///     provider: "example",
///     model: "demo",
///     price: price(
///       input: per_million(dollars(3)),
///       output: per_million(dollars(15)),
///       cache_write: per_million(microdollars(3_750_000)),
///       cache_read: per_million(microdollars(300_000)),
///     ),
///   )
/// }
/// ```
pub fn price(
  input input: PerMillion,
  output output: PerMillion,
  cache_write cache_write: PerMillion,
  cache_read cache_read: PerMillion,
) -> Price {
  Price(input, output, cache_write, cache_read)
}

/// Start an empty table with a version for later audit.
///
/// ### Configure a versioned price table <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/rates.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/money.{dollars, microdollars}
/// import dream_agent/usage.{type Prices, per_million, price, prices, set_price}
///
/// pub fn rates() -> Prices {
///   prices(version: "catalog-v1")
///   |> set_price(
///     provider: "example",
///     model: "demo",
///     price: price(
///       input: per_million(dollars(3)),
///       output: per_million(dollars(15)),
///       cache_write: per_million(microdollars(3_750_000)),
///       cache_read: per_million(microdollars(300_000)),
///     ),
///   )
/// }
/// ```
pub fn prices(version version: String) -> Prices {
  Prices(version, new())
}

/// Insert or replace one provider and model pair, preserving all other entries.
///
/// ### Configure a versioned price table <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/rates.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/money.{dollars, microdollars}
/// import dream_agent/usage.{type Prices, per_million, price, prices, set_price}
///
/// pub fn rates() -> Prices {
///   prices(version: "catalog-v1")
///   |> set_price(
///     provider: "example",
///     model: "demo",
///     price: price(
///       input: per_million(dollars(3)),
///       output: per_million(dollars(15)),
///       cache_write: per_million(microdollars(3_750_000)),
///       cache_read: per_million(microdollars(300_000)),
///     ),
///   )
/// }
/// ```
pub fn set_price(
  prices: Prices,
  provider provider: String,
  model model: String,
  price price: Price,
) -> Prices {
  Prices(..prices, entries: insert(prices.entries, #(provider, model), price))
}

/// Round each category up to whole microdollars before adding them.
/// A missing price remains unknown even for an empty receipt.
///
/// ### Distinguish unknown cost from a free request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/receipt.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/usage.{type Cost, Usage, prices, usage_to_cost}
///
/// pub fn receipt() -> Cost {
///   let usage = Usage(10, 2, 0, 0, 1, 0)
///   let table = prices(version: "catalog-v1")
///   usage_to_cost(usage, table, provider: "example", model: "demo")
///   // -> PriceNotSet("example", "demo", "catalog-v1", usage)
/// }
/// ```
pub fn usage_to_cost(
  usage: Usage,
  prices: Prices,
  provider provider: String,
  model model: String,
) -> Cost {
  case get(prices.entries, #(provider, model)) {
    Error(Nil) -> PriceNotSet(provider, model, prices.version, usage)
    Ok(price) ->
      Priced(
        provider,
        model,
        prices.version,
        usage,
        price,
        apply_price(usage, price),
      )
  }
}

/// Check every category independently before pricing an upper bound.
/// A negative rate can hide another charge when priced at maximum use.
///
/// ### Check every token rate before using a price as a bound <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/price_proof.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/usage.{type Price, has_nonnegative_rates}
///
/// pub fn price_proof(price: Price) -> Bool {
///   has_nonnegative_rates(price)
/// }
/// ```
pub fn has_nonnegative_rates(price: Price) -> Bool {
  all(
    [price.input, price.output, price.cache_write, price.cache_read],
    is_nonnegative_rate,
  )
}

fn is_nonnegative_rate(rate: PerMillion) -> Bool {
  let PerMillion(amount) = rate
  microdollars_to_int(amount) >= 0
}

fn apply_price(usage: Usage, price: Price) -> Microdollars {
  apply_rate(usage.input_tokens, price.input)
  |> add_cost(apply_rate(usage.output_tokens, price.output))
  |> add_cost(apply_rate(usage.cache_write_tokens, price.cache_write))
  |> add_cost(apply_rate(usage.cache_read_tokens, price.cache_read))
}

fn apply_rate(tokens: Int, rate: PerMillion) -> Microdollars {
  let PerMillion(amount) = rate
  let product = tokens * microdollars_to_int(amount)
  let whole = product / 1_000_000
  case product % 1_000_000 > 0 {
    True -> microdollars(whole + 1)
    False -> microdollars(whole)
  }
}
