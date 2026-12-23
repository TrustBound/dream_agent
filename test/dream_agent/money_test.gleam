//// Public cost arithmetic and the examples shipped with it.

import dream_agent/money.{
  type Microdollars, ConvertedCost, add_cost, apply_conversion, cents,
  conversion, dollars, format_dollars, microdollars, microdollars_to_int,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import snippets/credits.{credits}
import snippets/exact.{exact}
import snippets/total.{total}

pub fn tests() -> TestSuite {
  describe("Cost accounting", [
    it("preserve a count larger than a floating point integer", fn() {
      // Act
      let actual = microdollars_to_int(microdollars(9_007_199_254_740_993))

      // Assert
      actual
      |> should
      |> be_equal(9_007_199_254_740_993)
      |> or_fail_with(
        "Expected the operation to preserve a count larger than a floating point integer",
      )
    }),
    it("convert a whole dollar amount exactly", fn() {
      // Act
      let actual = microdollars_to_int(dollars(5))

      // Assert
      actual
      |> should
      |> be_equal(5_000_000)
      |> or_fail_with(
        "Expected the operation to convert a whole dollar amount exactly",
      )
    }),
    it("convert whole cents exactly", fn() {
      // Act
      let actual = microdollars_to_int(cents(25))

      // Assert
      actual
      |> should
      |> be_equal(250_000)
      |> or_fail_with("Expected the operation to convert whole cents exactly")
    }),
    it("keep a fraction of a cent when adding prices", fn() {
      // Act
      let actual = add_cost(cents(2), microdollars(1))

      // Assert
      actual
      |> should
      |> be_equal(microdollars(20_001))
      |> or_fail_with(
        "Expected the operation to keep a fraction of a cent when adding prices",
      )
    }),
    it("render a zero charge", fn() {
      // Act
      let actual = format_dollars(microdollars(0))

      // Assert
      actual
      |> should
      |> be_equal("$0.00")
      |> or_fail_with("Expected the operation to render a zero charge")
    }),
    it("show both places for whole cents", fn() {
      // Act
      let actual = format_dollars(cents(10))

      // Assert
      actual
      |> should
      |> be_equal("$0.10")
      |> or_fail_with(
        "Expected the operation to show both places for whole cents",
      )
    }),
    it("show the last microdollar", fn() {
      // Act
      let actual = format_dollars(microdollars(1))

      // Assert
      actual
      |> should
      |> be_equal("$0.000001")
      |> or_fail_with("Expected the operation to show the last microdollar")
    }),
    it("show no extra zeroes after a sub-cent charge", fn() {
      // Act
      let actual = format_dollars(microdollars(1250))

      // Assert
      actual
      |> should
      |> be_equal("$0.00125")
      |> or_fail_with(
        "Expected the operation to show no extra zeroes after a sub-cent charge",
      )
    }),
    it("keep the sign on a negative fractional dollar", fn() {
      // Act
      let actual = format_dollars(microdollars(-150))

      // Assert
      actual
      |> should
      |> be_equal("-$0.00015")
      |> or_fail_with(
        "Expected the operation to keep the sign on a negative fractional dollar",
      )
    }),
    it("carry a microdollar into the next dollar", fn() {
      // Act
      let actual =
        format_dollars(add_cost(microdollars(999_999), microdollars(1)))

      // Assert
      actual
      |> should
      |> be_equal("$1.00")
      |> or_fail_with(
        "Expected the operation to carry a microdollar into the next dollar",
      )
    }),
    it("use the supplied rounding function on the complete amount", fn() {
      // Arrange
      let rate =
        conversion(unit: "points", version: "v2", convert: cost_to_points)

      // Act
      let actual =
        apply_conversion(add_cost(microdollars(9999), microdollars(1)), rate)

      // Assert
      actual
      |> should
      |> be_equal(ConvertedCost(1, "points", "v2"))
      |> or_fail_with(
        "Expected the operation to use the supplied rounding function on the complete amount",
      )
    }),
    it("keep distinct versions with different rounding", fn() {
      // Arrange
      let rate =
        conversion(
          unit: "points",
          version: "v3",
          convert: cost_to_nearest_point,
        )

      // Act
      let actual = apply_conversion(microdollars(9999), rate)

      // Assert
      actual
      |> should
      |> be_equal(ConvertedCost(1, "points", "v3"))
      |> or_fail_with(
        "Expected the operation to keep distinct versions with different rounding",
      )
    }),
    it("display the sum in the quick example", fn() {
      // Act
      let actual = total()

      // Assert
      actual
      |> should
      |> be_equal("$1.25")
      |> or_fail_with(
        "Expected the operation to display the sum in the quick example",
      )
    }),
    it("round trip the value from the storage guide", fn() {
      // Act
      let actual = exact()

      // Assert
      actual
      |> should
      |> be_equal(1250)
      |> or_fail_with(
        "Expected the operation to round trip the value from the storage guide",
      )
    }),
    it("apply the credit example rounding and version", fn() {
      // Act
      let actual = credits()

      // Assert
      actual
      |> should
      |> be_equal(ConvertedCost(2, "credits", "2026-11"))
      |> or_fail_with(
        "Expected the operation to apply the credit example rounding and version",
      )
    }),
  ])
}

fn cost_to_points(cost: Microdollars) -> Int {
  microdollars_to_int(cost) / 10_000
}

fn cost_to_nearest_point(cost: Microdollars) -> Int {
  { microdollars_to_int(cost) + 5000 } / 10_000
}
