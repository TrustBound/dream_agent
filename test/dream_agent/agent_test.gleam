//// Pure agent definitions and managed inputs.

import dream_access.{Principal}
import dream_agent/agent.{type Agent, agent, get_name}
import dream_agent/execution.{StartCommand}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import snippets/standalone.{standalone}

pub fn tests() -> TestSuite {
  describe("Pure agent definitions and managed inputs", [
    it("name a standalone agent without a principal", fn() {
      // Act
      let actual = standalone()

      // Assert
      actual
      |> should
      |> be_equal("helper")
      |> or_fail_with(
        "Expected the operation to name a standalone agent without a principal",
      )
    }),
    it("retain the current principal in a managed start", fn() {
      // Arrange
      let definition: Agent(Nil, String, String) = agent(name: "helper")
      let actor = Principal("lee", "company", ["reviewer"])
      let command =
        StartCommand(agent: definition, input: "look up order", by: actor)

      // Act
      let actual = command.by

      // Assert
      actual
      |> should
      |> be_equal(Principal("lee", "company", ["reviewer"]))
      |> or_fail_with(
        "Expected the operation to retain the current principal in a managed start",
      )
    }),
    it("keep a typed input and definition in a managed command", fn() {
      // Arrange
      let definition: Agent(Nil, Int, Int) = agent(name: "counter")
      let command =
        StartCommand(
          agent: definition,
          input: 123,
          by: Principal("svc", "lab", []),
        )

      // Act
      let actual = #(get_name(command.agent), command.input)

      // Assert
      actual
      |> should
      |> be_equal(#("counter", 123))
      |> or_fail_with(
        "Expected the operation to keep a typed input and definition in a managed command",
      )
    }),
  ])
}
