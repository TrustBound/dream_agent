import connection.{Offline}
import dream_agent/goal.{
  Achieved, NotAssessed, PartiallyAchieved, Unknown, Unmet,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/list
import gleam/result.{map_error}
import refund.{Confirmed, EmailFailed, MissingReceipt, Revised, reconcile}
import workshop.{get_message}

pub fn tests() -> TestSuite {
  describe("refund", [
    it("rejects an approval after the amount changes", fn() {
      // Arrange
      let expected = Error("The refund changed. Request a fresh review.")
      // Act
      let actual = reconcile(Offline, Revised)
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),

    it("separates inconclusive payment evidence from an unchecked email", fn() {
      // Arrange
      let expected = Ok(#(Unknown, [Unknown, NotAssessed]))
      // Act
      let actual = assessment(MissingReceipt)
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),

    it("keeps a confirmed refund after a failed email", fn() {
      // Arrange
      let expected = Ok(#(PartiallyAchieved, [Achieved, Unmet]))
      // Act
      let actual = assessment(EmailFailed)
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),

    it("confirms the goal only after both receipts", fn() {
      // Arrange
      let expected = Ok(#(Achieved, [Achieved, Achieved]))
      // Act
      let actual = assessment(Confirmed)
      let message = map_error(actual, get_message)
      // Assert
      message
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the app to return the checked outcome")
    }),
  ])
}

fn assessment(scenario) {
  reconcile(Offline, scenario)
  |> result.map(fn(report) {
    #(report.overall, list.map(report.requirements, fn(item) { item.result }))
  })
}
