//// Pure agent definitions and managed inputs.

import dream_access.{
  Action, Actor, Allow, Deny, ForPerson, Principal, allow, anyone,
  authorize_action, create_agent_ref, permission, rules, through,
}
import dream_agent/agent.{
  type Agent, agent, create_binding, find_binding, get_agent, get_agent_ref,
  get_name,
}
import dream_agent/error.{AgentError}
import dream_agent/execution.{StartCommand}
import dream_agent/outcome.{AmbiguousAgent, UnknownAgent}
import dream_errors.{Conflict, Failed}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil}
import gleam/option.{None}
import snippets/registration.{registration}
import snippets/resolve_agent.{resolve_agent}
import snippets/standalone.{standalone}

type Operation {
  Read
}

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
        StartCommand(
          agent: create_binding(definition, reference: create_agent_ref(nil)),
          input: "look up order",
          by: actor,
        )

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
          agent: create_binding(definition, reference: create_agent_ref(nil)),
          input: 123,
          by: Principal("svc", "lab", []),
        )

      // Act
      let actual = #(get_name(get_agent(command.agent)), command.input)

      // Assert
      actual
      |> should
      |> be_equal(#("counter", 123))
      |> or_fail_with(
        "Expected the operation to keep a typed input and definition in a managed command",
      )
    }),
    it("use the registered reference in a delegated path and rule", fn() {
      // Arrange
      let person = Principal("lee", "lab", [])
      let key = create_agent_ref(nil)

      // Act
      let actual = registration(nil, by: person)

      // Assert
      actual
      |> should
      |> be_equal(#(through(anyone(), key), Actor(ForPerson(person), [key])))
      |> or_fail_with(
        "Expected the operation to use the registered reference in a delegated path and rule",
      )
    }),
    it("find the correct definition among repeated display names", fn() {
      // Arrange
      let definition: Agent(Nil, String, String) = agent(name: "Support")
      let key = create_agent_ref(nil)
      let support = create_binding(definition, reference: key)
      let other = create_binding(definition, reference: create_agent_ref(max))

      // Act
      let actual = find_binding(key, in: [other, support])

      // Assert
      actual
      |> should
      |> be_equal(Ok(support))
      |> or_fail_with(
        "Expected the operation to find the correct definition among repeated display names",
      )
    }),
    it("resolve the current label for an existing identity", fn() {
      // Arrange
      let key = create_agent_ref(nil)
      let renamed = create_binding(agent(name: "Orders"), reference: key)

      // Act
      let actual = resolve_agent(key, in: [renamed])

      // Assert
      actual
      |> should
      |> be_equal(Ok("Orders"))
      |> or_fail_with(
        "Expected the operation to resolve the current label for an existing identity",
      )
    }),
    it("fail when the trusted registry is empty", fn() {
      // Arrange
      let key = create_agent_ref(nil)

      // Act
      let actual = find_binding(key, in: [])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed("Unknown agent", AgentError(None, None, UnknownAgent(key)))),
      )
      |> or_fail_with(
        "Expected the operation to fail when the trusted registry is empty",
      )
    }),
    it("refuse a retired identity even when the label was reused", fn() {
      // Arrange
      let definition: Agent(Nil, String, String) = agent(name: "Support")
      let key = create_agent_ref(nil)
      let support = create_binding(definition, reference: key)
      let retired = create_agent_ref(max)

      // Act
      let actual = find_binding(retired, in: [support])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Unknown agent",
          AgentError(None, None, UnknownAgent(retired)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to refuse a retired identity even when the label was reused",
      )
    }),
    it("reject an ambiguous registration without choosing by list order", fn() {
      // Arrange
      let definition: Agent(Nil, String, String) = agent(name: "Support")
      let key = create_agent_ref(nil)
      let support = create_binding(definition, reference: key)
      let other = create_binding(agent(name: "Another"), reference: key)

      // Act
      let actual = find_binding(key, in: [support, other])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "Ambiguous agent registration",
          AgentError(None, None, AmbiguousAgent(key)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject an ambiguous registration without choosing by list order",
      )
    }),
    it("preserve delegated permission across a display name change", fn() {
      // Arrange
      let definition: Agent(Nil, String, String) = agent(name: "Support")
      let key = create_agent_ref(nil)
      let support = create_binding(definition, reference: key)
      let person = Principal("lee", "lab", [])
      let policy =
        rules()
        |> allow(anyone(), to: permission(Read))
        |> allow(
          through(anyone(), get_agent_ref(support)),
          to: permission(Read),
        )
      let renamed = create_binding(agent(name: "Orders"), reference: key)
      let actor = Actor(ForPerson(person), [get_agent_ref(renamed)])

      // Act
      let actual = authorize_action(policy, actor, Action(Read, "lab", None))

      // Assert
      actual
      |> should
      |> be_equal(Allow)
      |> or_fail_with(
        "Expected the operation to preserve delegated permission across a display name change",
      )
    }),
    it(
      "withhold delegated permission from a different identity with the same name",
      fn() {
        // Arrange
        let definition: Agent(Nil, String, String) = agent(name: "Support")
        let key = create_agent_ref(nil)
        let support = create_binding(definition, reference: key)
        let person = Principal("lee", "lab", [])
        let policy =
          rules()
          |> allow(anyone(), to: permission(Read))
          |> allow(
            through(anyone(), get_agent_ref(support)),
            to: permission(Read),
          )
        let replacement =
          create_binding(definition, reference: create_agent_ref(max))
        let actor = Actor(ForPerson(person), [get_agent_ref(replacement)])

        // Act
        let actual = authorize_action(policy, actor, Action(Read, "lab", None))

        // Assert
        actual
        |> should
        |> be_equal(Deny(
          "Add an allow rule with through for this agent and operation.",
        ))
        |> or_fail_with(
          "Expected the operation to withhold delegated permission from a different identity with the same name",
        )
      },
    ),
    it("reject a delegation through an extra unapproved agent", fn() {
      // Arrange
      let definition: Agent(Nil, String, String) = agent(name: "Support")
      let key = create_agent_ref(nil)
      let support = create_binding(definition, reference: key)
      let person = Principal("lee", "lab", [])
      let policy =
        rules()
        |> allow(anyone(), to: permission(Read))
        |> allow(
          through(anyone(), get_agent_ref(support)),
          to: permission(Read),
        )
      let actor = Actor(ForPerson(person), [key, create_agent_ref(max)])

      // Act
      let actual = authorize_action(policy, actor, Action(Read, "lab", None))

      // Assert
      actual
      |> should
      |> be_equal(Deny(
        "Add an allow rule with through for this agent and operation.",
      ))
      |> or_fail_with(
        "Expected the operation to reject a delegation through an extra unapproved agent",
      )
    }),
  ])
}
