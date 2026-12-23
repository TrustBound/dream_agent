import dream_agent/money.{dollars, microdollars}
import dream_agent/usage.{type Prices, per_million, price, prices, set_price}

pub fn rates() -> Prices {
  prices(version: "catalog-v1")
  |> set_price(
    provider: "example",
    model: "demo",
    price: price(
      input: per_million(dollars(3)),
      output: per_million(dollars(15)),
      cache_write: per_million(microdollars(3_750_000)),
      cache_read: per_million(microdollars(300_000)),
    ),
  )
}
