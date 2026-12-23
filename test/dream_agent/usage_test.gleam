//// Price receipts using typed categories and versioned rates.

import dream_agent/money.{dollars, microdollars}
import dream_agent/usage.{
  type Price, PriceNotSet, Priced, Usage, per_million, price, prices, set_price,
  usage_to_cost,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import snippets/rates.{rates}
import snippets/receipt.{receipt}

pub fn tests() -> TestSuite {
  describe("Token prices", [
    it("price input, output, cache writes and reads separately", fn() {
      // Arrange
      let usage = Usage(4, 2, 3, 7, 2, 4)
      let table = rates()

      // Act
      let actual =
        usage_to_cost(usage, table, provider: "example", model: "demo")

      // Assert
      actual
      |> should
      |> be_equal(Priced(
        "example",
        "demo",
        "catalog-v1",
        usage,
        sample_price(),
        microdollars(57),
      ))
      |> or_fail_with(
        "Expected the operation to price input, output, cache writes and reads separately",
      )
    }),
    it("round a partial microdollar up in each category", fn() {
      // Arrange
      let usage = Usage(0, 0, 1, 1, 1, 0)
      let table = rates()

      // Act
      let actual =
        usage_to_cost(usage, table, provider: "example", model: "demo")

      // Assert
      actual
      |> should
      |> be_equal(Priced(
        "example",
        "demo",
        "catalog-v1",
        usage,
        sample_price(),
        microdollars(5),
      ))
      |> or_fail_with(
        "Expected the operation to round a partial microdollar up in each category",
      )
    }),
    it("keep exact million-token products", fn() {
      // Arrange
      let usage = Usage(0, 0, 1_000_000, 1_000_000, 1, 1)
      let table = rates()

      // Act
      let actual =
        usage_to_cost(usage, table, provider: "example", model: "demo")

      // Assert
      actual
      |> should
      |> be_equal(Priced(
        "example",
        "demo",
        "catalog-v1",
        usage,
        sample_price(),
        microdollars(4_050_000),
      ))
      |> or_fail_with(
        "Expected the operation to keep exact million-token products",
      )
    }),
    it("preserve large exact token totals", fn() {
      // Arrange
      let usage = Usage(3_002_399_751_580_331, 0, 0, 0, 1, 0)
      let table = rates()

      // Act
      let actual =
        usage_to_cost(usage, table, provider: "example", model: "demo")

      // Assert
      actual
      |> should
      |> be_equal(Priced(
        "example",
        "demo",
        "catalog-v1",
        usage,
        sample_price(),
        microdollars(9_007_199_254_740_993),
      ))
      |> or_fail_with(
        "Expected the operation to preserve large exact token totals",
      )
    }),
    it("price zero usage without inventing a charge", fn() {
      // Arrange
      let usage = Usage(0, 0, 0, 0, 0, 0)
      let table = rates()

      // Act
      let actual =
        usage_to_cost(usage, table, provider: "example", model: "demo")

      // Assert
      actual
      |> should
      |> be_equal(Priced(
        "example",
        "demo",
        "catalog-v1",
        usage,
        sample_price(),
        microdollars(0),
      ))
      |> or_fail_with(
        "Expected the operation to price zero usage without inventing a charge",
      )
    }),
    it("keep requests and tool counts without charging token rates", fn() {
      // Arrange
      let usage = Usage(0, 0, 0, 0, 9, 4)
      let table = rates()

      // Act
      let actual =
        usage_to_cost(usage, table, provider: "example", model: "demo")

      // Assert
      actual
      |> should
      |> be_equal(Priced(
        "example",
        "demo",
        "catalog-v1",
        usage,
        sample_price(),
        microdollars(0),
      ))
      |> or_fail_with(
        "Expected the operation to keep requests and tool counts without charging token rates",
      )
    }),
    it("preserve an explicit free price on replacement", fn() {
      // Arrange
      let usage = Usage(12, 27, 3, 5, 1, 0)
      let table =
        rates()
        |> set_price(provider: "example", model: "demo", price: free_price())

      // Act
      let actual =
        usage_to_cost(usage, table, provider: "example", model: "demo")

      // Assert
      actual
      |> should
      |> be_equal(Priced(
        "example",
        "demo",
        "catalog-v1",
        usage,
        free_price(),
        microdollars(0),
      ))
      |> or_fail_with(
        "Expected the operation to preserve an explicit free price on replacement",
      )
    }),
    it("look up the provider as well as the model", fn() {
      // Arrange
      let usage = Usage(1, 2, 3, 4, 1, 0)
      let table = rates()

      // Act
      let actual = usage_to_cost(usage, table, provider: "other", model: "demo")

      // Assert
      actual
      |> should
      |> be_equal(PriceNotSet("other", "demo", "catalog-v1", usage))
      |> or_fail_with(
        "Expected the operation to look up the provider as well as the model",
      )
    }),
    it("avoid guessing a price from another model", fn() {
      // Arrange
      let usage = Usage(1, 2, 3, 4, 1, 0)
      let table = rates()

      // Act
      let actual =
        usage_to_cost(usage, table, provider: "example", model: "other")

      // Assert
      actual
      |> should
      |> be_equal(PriceNotSet("example", "other", "catalog-v1", usage))
      |> or_fail_with(
        "Expected the operation to avoid guessing a price from another model",
      )
    }),
    it("leave an empty unpriced receipt unknown", fn() {
      // Arrange
      let usage = Usage(0, 0, 0, 0, 0, 0)
      let table = prices(version: "catalog-v1")

      // Act
      let actual =
        usage_to_cost(usage, table, provider: "example", model: "demo")

      // Assert
      actual
      |> should
      |> be_equal(PriceNotSet("example", "demo", "catalog-v1", usage))
      |> or_fail_with(
        "Expected the operation to leave an empty unpriced receipt unknown",
      )
    }),
    it("preserve an unrelated model when setting a price", fn() {
      // Arrange
      let usage = Usage(1, 0, 0, 0, 1, 0)
      let table =
        rates()
        |> set_price(provider: "example", model: "other", price: free_price())

      // Act
      let actual =
        usage_to_cost(usage, table, provider: "example", model: "demo")

      // Assert
      actual
      |> should
      |> be_equal(Priced(
        "example",
        "demo",
        "catalog-v1",
        usage,
        sample_price(),
        microdollars(3),
      ))
      |> or_fail_with(
        "Expected the operation to preserve an unrelated model when setting a price",
      )
    }),
    it("preserve the version of a missing price in the guide", fn() {
      // Act
      let actual = receipt()

      // Assert
      actual
      |> should
      |> be_equal(PriceNotSet(
        "example",
        "demo",
        "catalog-v1",
        Usage(10, 2, 0, 0, 1, 0),
      ))
      |> or_fail_with(
        "Expected the operation to preserve the version of a missing price in the guide",
      )
    }),
  ])
}

fn sample_price() -> Price {
  price(
    input: per_million(dollars(3)),
    output: per_million(dollars(15)),
    cache_write: per_million(microdollars(3_750_000)),
    cache_read: per_million(microdollars(300_000)),
  )
}

fn free_price() -> Price {
  let free = per_million(microdollars(0))
  price(input: free, output: free, cache_write: free, cache_read: free)
}
