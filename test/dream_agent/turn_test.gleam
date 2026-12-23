//// Inspect work and submit values without a runtime or live integration.

import dream_agent/agent.{add_tool, agent, input, model}
import dream_agent/error.{AgentError}
import dream_agent/failure.{MissingExecution}
import dream_agent/message.{UserMessage, UserText}
import dream_agent/mock_model.{create_text_reply}
import dream_agent/outcome.{ConfigInvalid}
import dream_agent/provider.{
  Model, ModelOptions, StableInstructions, ToolDefinition,
}
import dream_agent/schema.{schema_to_json, string_schema}
import dream_agent/turn.{
  ModelWork, NeedModel, create_reply, create_state, get_plan, get_request_input,
}
import dream_agent/usage.{Usage}
import dream_errors.{Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/json.{to_string}
import gleam/option.{None, Some}
import snippets/assistant.{assistant}
import snippets/calculator.{calculator}
import snippets/echo_tool.{echo_tool}
import snippets/first_plan.{first_plan}
import snippets/inspect_work.{inspect_work}
import snippets/model_answer.{model_answer}
import snippets/scripted_model.{scripted_model}

pub fn tests() -> TestSuite {
  describe("Typed turn planning", [
    it("repeat inspection of the identical scripted state", fn() {
      // Arrange
      let state =
        create_state(
          calculator(scripted_model()),
          input: 21,
          reference: "standalone",
        )
      let assert Ok(NeedModel(request)) = get_plan(state)
      let first = Ok(NeedModel(request))

      // Act
      let actual = get_plan(state)

      // Assert
      actual
      |> should
      |> be_equal(first)
      |> or_fail_with(
        "Expected the operation to repeat inspection of the identical scripted state",
      )
    }),
    it("retain the pending work when the harness prepares a reply", fn() {
      // Arrange
      let state =
        create_state(
          calculator(scripted_model()),
          input: 21,
          reference: "standalone",
        )
      let assert Ok(NeedModel(request)) = get_plan(state)
      let response =
        create_text_reply(
          "42",
          message_id: "answer",
          usage: Usage(1, 2, 0, 0, 1, 0),
        )
      let _prepared = create_reply(request, result: Ok(response))

      // Act
      let actual = get_plan(state)

      // Assert
      actual
      |> should
      |> be_equal(Ok(NeedModel(request)))
      |> or_fail_with(
        "Expected the operation to retain the pending work when the harness prepares a reply",
      )
    }),
    it("retain the same failure on repeated inspection", fn() {
      // Arrange
      let state =
        create_state(agent(name: "empty"), input: 21, reference: "standalone")
      let assert Error(reason) = get_plan(state)
      let first = Error(reason)

      // Act
      let actual = get_plan(state)

      // Assert
      actual
      |> should
      |> be_equal(first)
      |> or_fail_with(
        "Expected the operation to retain the same failure on repeated inspection",
      )
    }),
    it("inspect the model and ordered prompt without any services", fn() {
      // Arrange
      let assert Ok(NeedModel(request)) =
        first_plan(assistant(), "Hello", reference: "run")

      // Act
      let actual = inspect_work(request)

      // Assert
      actual
      |> should
      |> be_equal(ModelWork(
        Model("example", "small", ModelOptions([])),
        [StableInstructions("Translate the given sentence.")],
        [],
        [UserMessage([UserText("Hello")])],
        None,
      ))
      |> or_fail_with(
        "Expected the operation to inspect the model and ordered prompt without any services",
      )
    }),
    it("prepare a typed input and preserve the output requirements", fn() {
      // Arrange
      let assert Ok(NeedModel(request)) =
        first_plan(calculator(scripted_model()), 21, reference: "turn")
      let work = get_request_input(request)
      let assert Some(schema) = work.output

      // Act
      let actual = #(work.messages, to_string(schema))

      // Assert
      actual
      |> should
      |> be_equal(#(
        [UserMessage([UserText("Double 21")])],
        "{\"type\":\"integer\"}",
      ))
      |> or_fail_with(
        "Expected the operation to prepare a typed input and preserve the output requirements",
      )
    }),
    it("provide the model with tool declarations without invoking a tool", fn() {
      // Arrange
      let definition =
        agent(name: "local") |> model(scripted_model()) |> add_tool(echo_tool())
      let assert Ok(NeedModel(request)) =
        first_plan(definition, "Hello", reference: "turn")
      let assert Ok(format) = schema_to_json(string_schema())

      // Act
      let actual = get_request_input(request).tools

      // Assert
      actual
      |> should
      |> be_equal([ToolDefinition("greet", "Greet a person", format)])
      |> or_fail_with(
        "Expected the operation to provide the model with tool declarations without invoking a tool",
      )
    }),
    it("report an invalid agent before formatting private input", fn() {
      // Arrange
      let definition = agent(name: "empty") |> input(unexpected_input)
      let state = create_state(definition, input: "private", reference: "run")

      // Act
      let actual = get_plan(state)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Agent needs a model or a stage",
          AgentError(None, Some("empty"), ConfigInvalid(MissingExecution)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to report an invalid agent before formatting private input",
      )
    }),
    it("wrap the response with the same typed request in the guide", fn() {
      // Arrange
      let assert Ok(NeedModel(request)) =
        first_plan(assistant(), "Hello", reference: "first")
      let response =
        create_text_reply(
          "Bonjour",
          message_id: "answer",
          usage: Usage(1, 2, 0, 0, 1, 0),
        )
      let expected = create_reply(request, result: Ok(response))

      // Act
      let actual = model_answer(request, response)

      // Assert
      actual
      |> should
      |> be_equal(expected)
      |> or_fail_with(
        "Expected the operation to wrap the response with the same typed request in the guide",
      )
    }),
  ])
}

fn unexpected_input(_value: String) -> String {
  panic as "The input formatter must not run on an invalid definition"
}
