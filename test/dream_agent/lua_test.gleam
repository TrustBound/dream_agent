//// Only synthetic scripts run here. The initializer alone cannot bound resources.

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}

pub fn tests() -> TestSuite {
  describe("Workflow interpreter state", [
    it("remove ambient globals and module loading paths", fn() {
      // Act
      let actual = check_globals()
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with(
        "Expected to remove ambient globals and module loading paths",
      )
    }),
    it("deny direct clock, random and print calls", fn() {
      // Act
      let actual = check_calls()
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with("Expected to deny direct clock, random and print calls")
    }),
    it("allow the registered host without restoring removed globals", fn() {
      // Act
      let actual = check_host()
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with(
        "Expected to allow the registered host without restoring removed globals",
      )
    }),
    it("isolate host functions and script values between initializations", fn() {
      // Act
      let actual = check_fresh_state()
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with(
        "Expected to isolate host functions and script values between initializations",
      )
    }),
  ])
}

@external(erlang, "dream_agent_lua_fixture", "check_globals")
fn check_globals() -> Bool

@external(erlang, "dream_agent_lua_fixture", "check_calls")
fn check_calls() -> Bool

@external(erlang, "dream_agent_lua_fixture", "check_host")
fn check_host() -> Bool

@external(erlang, "dream_agent_lua_fixture", "check_fresh_state")
fn check_fresh_state() -> Bool
