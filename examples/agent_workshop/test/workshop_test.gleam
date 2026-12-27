import dream_agent/history.{create_denial}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import workshop.{Rejected, get_message}

pub fn tests() -> TestSuite {
  describe("workshop", [
    it("keeps the private cause out of a displayed failure", fn() {
      // Arrange
      let problem =
        Rejected("Request rejected.", create_denial("private detail"))
      // Act
      let actual = get_message(problem)
      // Assert
      actual
      |> should
      |> be_equal("Request rejected.")
      |> or_fail_with("Expected only the public message")
    }),
  ])
}
