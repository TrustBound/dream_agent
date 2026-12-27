import connection.{Offline}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/result.{map_error}
import trip.{run_trip}
import workshop.{get_message}

pub fn tests() -> TestSuite {
  describe("trip", [
    it("asks for the missing forecast", fn() {
      // Arrange
      let expected = Ok("What is the forecast, rain or sun?")
      // Act
      let actual = run_trip(Offline, "Lima", [])
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),

    it("uses the chosen rain gear", fn() {
      // Arrange
      let expected = Ok("Reminder — Pack a raincoat for Lisbon.")
      // Act
      let actual = run_trip(Offline, "Lisbon", ["rain"])
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),

    it("uses the chosen sun gear", fn() {
      // Arrange
      let expected = Ok("Reminder — Pack a sun hat for Lima.")
      // Act
      let actual = run_trip(Offline, "Lima", ["sun"])
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),

    it("rejects an undeclared forecast", fn() {
      // Arrange
      let expected = Error("Choose rain or sun.")
      // Act
      let actual = run_trip(Offline, "Lima", ["snow"])
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),

    it("blocks a passport field before the model sees it", fn() {
      // Arrange
      let expected = Error("Request rejected.")
      // Act
      let actual = run_trip(Offline, "passport=demo", ["rain"])
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),
  ])
}
