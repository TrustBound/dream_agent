import connection.{Offline}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/result.{map_error}
import handbook.{Team, Visitor, answer}
import workshop.{get_message}

pub fn tests() -> TestSuite {
  describe("handbook", [
    it("quotes the matching section for different authorized roles", fn() {
      // Arrange
      let expected = Ok("Leave (§4) — Send the dates to your manager.")
      // Act
      let actual = answer(Offline, Team, "leave")
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),

    it("denies the same passage when a visitor joins", fn() {
      // Arrange
      let expected = Error("Cannot share the handbook with this audience.")
      // Act
      let actual = answer(Offline, Visitor, "leave")
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),

    it("declines to invent a source", fn() {
      // Arrange
      let expected = Ok("No matching section.")
      // Act
      let actual = answer(Offline, Team, "coffee")
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),
  ])
}
