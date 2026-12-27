import connection.{Offline}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/result.{map_error}
import order_desk.{run_lookup}
import workshop.{get_message}

pub fn tests() -> TestSuite {
  describe("order_desk", [
    it("reads the status of B7", fn() {
      // Arrange
      let expected = Ok("In transit.")
      // Act
      let actual = run_lookup(Offline, "B7")
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),

    it("reads the status of R2", fn() {
      // Arrange
      let expected = Ok("Delivered.")
      // Act
      let actual = run_lookup(Offline, "R2")
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),

    it("keeps missing orders out of the answer", fn() {
      // Arrange
      let expected = Ok("No matching order.")
      // Act
      let actual = run_lookup(Offline, "Z9")
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),
  ])
}
