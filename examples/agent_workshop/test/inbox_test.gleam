import connection.{Offline}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/result.{map_error}
import inbox.{classify, run_ticket}
import workshop.{get_message, text}

pub fn tests() -> TestSuite {
  describe("inbox", [
    it("routes a receipt request to accounts", fn() {
      // Arrange
      let expected = Ok("accounts — Open Billing and select Download receipt.")
      // Act
      let actual = run_ticket(Offline, "Receipt please")
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),

    it("asks for an order when a parcel is missing", fn() {
      // Arrange
      let expected = Ok("delivery — Which order should I track?")
      // Act
      let actual = run_ticket(Offline, "My parcel is late")
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),

    it("asks for clarification on conflicting signals", fn() {
      // Arrange
      let expected = Ok("front desk — What can I help you with?")
      // Act
      let actual = run_ticket(Offline, "parcel receipt")
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),

    it("rejects a team outside the declared choices", fn() {
      // Arrange
      let expected = Error("Reply rejected.")
      // Act
      let actual =
        classify(Offline, "ticket", fn(_) { Ok(text("{\"queue\":\"admin\"}")) })
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),
  ])
}
