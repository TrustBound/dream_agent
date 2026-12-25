//// Inspect work and submit values without a runtime or live integration.

import dream_agent/agent.{
  type Agent, add_tool, agent, input, instructions, model, output, parse_output,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  type SchemaFault as Fault, Field, Index, InvalidCorrectionCount,
  MissingExecution, MissingField, Overloaded, SchemaFault,
}
import dream_agent/message.{
  type ToolResult, AssistantMessage, AssistantText, Cancelled, Denied, Failed,
  OutcomeUnknown, ProviderItem, Reasoning, ResultText, Succeeded, ToolResult,
  ToolResultMessage, ToolUse, UserMessage, UserText, create_provider_data,
}
import dream_agent/mock_model.{create_text_reply}
import dream_agent/outcome.{
  type ReplyMismatch, AnswerInvalid, ConfigInvalid, IncompatibleAnswer,
  InvalidStepReply, InvalidToolResults, OutputInvalid, ProviderFailed,
  WrongBranch, WrongExecution, WrongStep,
}
import dream_agent/provider.{
  type ModelResponse, ContextFull, Model, ModelOptions, ModelRefused,
  ModelResponse, OutputTokensReached, PausedByProvider, StableInstructions,
  ToolDefinition, ToolUseRequested,
}
import dream_agent/schema.{
  type Schema, build_schema, field, integer_schema, list_schema, schema_to_json,
  string_schema,
}
import dream_agent/turn.{
  type ModelWork, type Plan, type Reply, type State, AllowCorrections,
  InvalidOutput, ModelWork, NeedModel, NeedTools, NextTurn, NoCorrections,
  NotDispatched, Produced, RecordedResult, ToolBatch, ToolBatchResult,
  ToolProposal, UnconfirmedEffect, apply_checked_reply, apply_reply,
  create_checked_turn, create_reply, create_state, get_checked_plan, get_plan,
  get_request_input,
}
import dream_agent/usage.{Usage}
import dream_errors.{type Error, Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/json.{string, to_string}
import gleam/option.{None, Some}
import snippets/advance.{advance}
import snippets/assistant.{assistant}
import snippets/calculator.{calculator}
import snippets/check_answer.{check_answer}
import snippets/echo_tool.{echo_tool}
import snippets/first_plan.{first_plan}
import snippets/inspect_work.{inspect_work}
import snippets/interrupted_reply.{interrupted_reply}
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
    it("return the typed value to the matching driver", fn() {
      // Arrange
      let #(state, reply) = translation()

      // Act
      let actual = advance(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced("Bonjour")))
      |> or_fail_with(
        "Expected the operation to return the typed value to the matching driver",
      )
    }),
    it("reject the accepted reply on its successor", fn() {
      // Arrange
      let #(state, reply) = translation()
      let assert Ok(done) = apply_reply(state, reply)

      // Act
      let actual = apply_reply(done, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(WrongStep)))
      |> or_fail_with(
        "Expected the operation to reject the accepted reply on its successor",
      )
    }),
    it("reject a different execution with the same prompt", fn() {
      // Arrange
      let #(_, reply) = translation()
      let other = create_state(assistant(), input: "Hello", reference: "other")

      // Act
      let actual = apply_reply(other, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(WrongExecution)))
      |> or_fail_with(
        "Expected the operation to reject a different execution with the same prompt",
      )
    }),
    it("reject a reply from an independently prepared branch", fn() {
      // Arrange
      let #(_, reply) = translation()
      let other = create_state(assistant(), input: "Hello", reference: "source")

      // Act
      let actual = apply_reply(other, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(WrongBranch)))
      |> or_fail_with(
        "Expected the operation to reject a reply from an independently prepared branch",
      )
    }),
    it(
      "reject a different definition despite matching reference and input",
      fn() {
        // Arrange
        let #(_, reply) = translation()
        let other =
          create_state(
            assistant() |> instructions("Reply in German"),
            input: "Hello",
            reference: "source",
          )

        // Act
        let actual = apply_reply(other, reply)

        // Assert
        actual
        |> should
        |> be_equal(Error(mismatch(WrongBranch)))
        |> or_fail_with(
          "Expected the operation to reject a different definition despite matching reference and input",
        )
      },
    ),
    it("keep a configuration failure when a reply arrives", fn() {
      // Arrange
      let #(_, reply) = translation()
      let broken =
        create_state(agent(name: "empty"), input: "Hello", reference: "source")
      let assert Error(reason) = get_plan(broken)

      // Act
      let actual = apply_reply(broken, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(reason))
      |> or_fail_with(
        "Expected the operation to keep a configuration failure when a reply arrives",
      )
    }),
    it("check the branch before reading a foreign provider failure", fn() {
      // Arrange
      let state = create_state(assistant(), input: "Hello", reference: "source")
      let assert Ok(NeedModel(request)) = get_plan(state)
      let reason =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ProviderFailed("call", Overloaded),
        ))
      let reply = create_reply(request, result: Error(reason))
      let other =
        create_state(assistant(), input: "changed", reference: "source")

      // Act
      let actual = apply_reply(other, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(WrongBranch)))
      |> or_fail_with(
        "Expected the operation to check the branch before reading a foreign provider failure",
      )
    }),
    it("keep the same request after a foreign reply is rejected", fn() {
      // Arrange
      let #(_, reply) = translation()
      let other = create_state(assistant(), input: "Hello", reference: "other")
      let assert Ok(NeedModel(original)) = get_plan(other)
      let assert Error(Invalid(
        _,
        AgentError(_, _, InvalidStepReply(WrongExecution)),
      )) = apply_reply(other, reply)

      // Act
      let actual = get_plan(other)

      // Assert
      actual
      |> should
      |> be_equal(Ok(NeedModel(original)))
      |> or_fail_with(
        "Expected the operation to keep the same request after a foreign reply is rejected",
      )
    }),
    it("keep a provider refusal out of the output", fn() {
      // Arrange
      let state = create_state(assistant(), input: "Hello", reference: "source")
      let assert Ok(NeedModel(request)) = get_plan(state)
      let answer =
        create_text_reply(
          "Bonjour",
          message_id: "answer",
          usage: Usage(1, 2, 0, 0, 1, 0),
        )
      let reply =
        create_reply(
          request,
          result: Ok(ModelResponse(..answer, stop: ModelRefused)),
        )

      // Act
      let actual = apply_reply(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(IncompatibleAnswer)))
      |> or_fail_with(
        "Expected the operation to keep a provider refusal out of the output",
      )
    }),
    it("keep the exact nested field path on an invalid output draft", fn() {
      // Arrange
      let definition = structured_example()
      let state = create_state(definition, input: "amount", reference: "typed")
      let assert Ok(NeedModel(request)) = get_plan(state)
      let reply = model_answer(request, text_answer("{\"items\":[{}]}"))

      // Act
      let assert Error(Invalid(_, AgentError(_, _, AnswerInvalid(fault)))) =
        apply_reply(state, reply)

      // Assert
      fault
      |> should
      |> be_equal(SchemaFault(
        [Field("items"), Index(0), Field("amount")],
        MissingField,
      ))
      |> or_fail_with("Expected the missing amount in the first item")
    }),
    it("retain a malformed document as a private diagnostic", fn() {
      // Arrange
      let definition = structured_example()
      let state = create_state(definition, input: "amount", reference: "typed")
      let assert Ok(NeedModel(request)) = get_plan(state)
      let assert Error(expected) = parse_output(definition, "{")

      // Act
      let actual = apply_reply(state, model_answer(request, text_answer("{")))

      // Assert
      actual
      |> should
      |> be_equal(Error(expected))
      |> or_fail_with("Expected the schema reader's original JSON fault")
    }),
    it("use the same nested schema for the request and checked reply", fn() {
      // Arrange
      let state =
        create_state(structured_example(), input: "amount", reference: "typed")
      let assert Ok(NeedModel(request)) = get_plan(state)
      let assert Some(sent) = get_request_input(request).output
      let assert Ok(expected) = schema_to_json(item_totals())
      let reply =
        model_answer(request, text_answer("{\"items\":[{\"amount\":42}]}"))

      // Act
      let actual = advance(state, reply)

      // Assert
      #(to_string(sent), actual)
      |> should
      |> be_equal(#(to_string(expected), Ok(Produced([42]))))
      |> or_fail_with(
        "Expected an integer list checked with the requested schema",
      )
    }),
    it("reject negative corrections before planning a call", fn() {
      // Arrange
      let state = totals_state()

      // Act
      let assert Error(Invalid(_, cause)) =
        create_checked_turn(
          state,
          corrections: AllowCorrections(-1, private_hint),
        )

      // Assert
      cause.reason
      |> should
      |> be_equal(ConfigInvalid(InvalidCorrectionCount(-1)))
      |> or_fail_with("Expected a typed configuration error")
    }),
    it("reject zero enabled corrections before planning a call", fn() {
      // Arrange
      let state = totals_state()

      // Act
      let assert Error(Invalid(_, cause)) =
        create_checked_turn(
          state,
          corrections: AllowCorrections(0, private_hint),
        )

      // Assert
      cause.reason
      |> should
      |> be_equal(ConfigInvalid(InvalidCorrectionCount(0)))
      |> or_fail_with("Expected a typed configuration error")
    }),
    it("stop on the first malformed draft with corrections disabled", fn() {
      // Arrange
      let state = totals_state()
      let assert Ok(turn) =
        create_checked_turn(state, corrections: NoCorrections)
      let assert Ok(NeedModel(request)) = get_checked_plan(turn)
      let assert Error(Invalid(_, AgentError(_, _, AnswerInvalid(expected)))) =
        parse_output(structured_example(), "{")

      // Act
      let assert Ok(InvalidOutput(outcome, fault)) =
        apply_checked_reply(turn, model_answer(request, text_answer("{")))

      // Assert
      #(outcome, fault)
      |> should
      |> be_equal(#(OutputInvalid(1), expected))
      |> or_fail_with("Expected the initial answer and its private diagnostic")
    }),
    it(
      "send only approved feedback and leave the invalid draft out of the plan",
      fn() {
        // Arrange
        let state = totals_state()

        // Act
        let assert Ok(NextTurn(next)) =
          check_answer(state, AllowCorrections(1, private_hint), missing_amount)
        let assert Ok(NeedModel(request)) = get_checked_plan(next)

        // Assert
        get_request_input(request).messages
        |> should
        |> be_equal([
          UserMessage([UserText("amount")]),
          UserMessage([UserText("Supply the first amount")]),
        ])
        |> or_fail_with("Expected safe feedback without a draft")
      },
    ),
    it("produce a checked value on the last permitted correction", fn() {
      // Arrange
      let assert Ok(NextTurn(next)) =
        check_answer(
          totals_state(),
          AllowCorrections(1, private_hint),
          missing_amount,
        )
      let assert Ok(NeedModel(request)) = get_checked_plan(next)
      let reply =
        model_answer(request, text_answer("{\"items\":[{\"amount\":42}]}"))

      // Act
      let assert Ok(NextTurn(done)) = apply_checked_reply(next, reply)

      // Assert
      get_checked_plan(done)
      |> should
      |> be_equal(Ok(Produced([42])))
      |> or_fail_with(
        "Expected the original schema to validate the corrected answer",
      )
    }),
    it(
      "stop after the configured corrections and count the original answer",
      fn() {
        // Arrange
        let assert Ok(NextTurn(next)) =
          check_answer(
            totals_state(),
            AllowCorrections(2, private_hint),
            missing_amount,
          )
        let assert Ok(first) = get_checked_plan(next)
        let assert Ok(NextTurn(last)) =
          apply_checked_reply(next, missing_amount(first))
        let assert Ok(plan) = get_checked_plan(last)

        // Act
        let assert Ok(InvalidOutput(outcome, _)) =
          apply_checked_reply(last, missing_amount(plan))

        // Assert
        outcome
        |> should
        |> be_equal(OutputInvalid(3))
        |> or_fail_with("Expected one initial answer and two corrections")
      },
    ),
    it("preserve a feedback refusal without sending a draft", fn() {
      // Arrange
      let assert Ok(turn) =
        create_checked_turn(
          totals_state(),
          corrections: AllowCorrections(1, private_hint),
        )
      let assert Ok(NeedModel(request)) = get_checked_plan(turn)

      // Act
      let actual =
        apply_checked_reply(turn, model_answer(request, text_answer("{")))

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(IncompatibleAnswer)))
      |> or_fail_with("Expected the feedback error to stop correction")
    }),
    it(
      "preserve a provider failure even if its cause resembles a schema fault",
      fn() {
        // Arrange
        let assert Ok(turn) =
          create_checked_turn(
            totals_state(),
            corrections: AllowCorrections(1, private_hint),
          )
        let assert Ok(NeedModel(request)) = get_checked_plan(turn)
        let assert Error(problem) =
          parse_output(structured_example(), "{\"items\":[{}]}")

        // Act
        let actual =
          apply_checked_reply(
            turn,
            create_reply(request, result: Error(problem)),
          )

        // Assert
        actual
        |> should
        |> be_equal(Error(problem))
        |> or_fail_with(
          "Expected only a returned model answer to request correction",
        )
      },
    ),
    it("read the final value using the typed output schema", fn() {
      // Arrange
      let definition = calculator(scripted_model())
      let state = create_state(definition, input: 21, reference: "turn")
      let assert Ok(NeedModel(request)) = get_plan(state)

      // Act
      let actual = advance(state, model_answer(request, text_answer("42")))

      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced(42)))
      |> or_fail_with(
        "Expected the operation to read the final value using the typed output schema",
      )
    }),
    it("preserve the schema fault from the declared output reader", fn() {
      // Arrange
      let definition = calculator(scripted_model())
      let state = create_state(definition, input: 21, reference: "turn")
      let assert Ok(NeedModel(request)) = get_plan(state)
      let assert Error(expected) = parse_output(definition, "false")

      // Act
      let actual = advance(state, model_answer(request, text_answer("false")))

      // Assert
      actual
      |> should
      |> be_equal(Error(expected))
      |> or_fail_with(
        "Expected the operation to preserve the schema fault from the declared output reader",
      )
    }),
    it("combine only assistant text from a multipart answer", fn() {
      // Arrange
      let state = create_state(assistant(), input: "Hello", reference: "turn")
      let assert Ok(NeedModel(request)) = get_plan(state)
      let data =
        create_provider_data(
          provider: "example",
          kind: "private",
          payload: string("opaque"),
        )
      let answer =
        ModelResponse(..text_answer(""), parts: [
          AssistantText("Bon"),
          Reasoning("private", data),
          ProviderItem(data),
          AssistantText("jour"),
        ])

      // Act
      let actual = advance(state, model_answer(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced("Bonjour")))
      |> or_fail_with(
        "Expected the operation to combine only assistant text from a multipart answer",
      )
    }),
    it("preserve an explicit empty string answer", fn() {
      // Arrange
      let state = create_state(assistant(), input: "Hello", reference: "turn")
      let assert Ok(NeedModel(request)) = get_plan(state)

      // Act
      let actual = advance(state, model_answer(request, text_answer("")))

      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced("")))
      |> or_fail_with(
        "Expected the operation to preserve an explicit empty string answer",
      )
    }),
    it("propagate the original provider error unchanged", fn() {
      // Arrange
      let state = create_state(assistant(), input: "Hello", reference: "turn")
      let assert Ok(NeedModel(request)) = get_plan(state)
      let reason =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ProviderFailed("request", Overloaded),
        ))
      let reply = create_reply(request, result: Error(reason))

      // Act
      let actual = apply_reply(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(reason))
      |> or_fail_with(
        "Expected the operation to propagate the original provider error unchanged",
      )
    }),
    it("present the complete ordered proposals and tool definitions", fn() {
      // Arrange
      let state = greeting()
      let assert Ok(NeedModel(request)) = get_plan(state)
      let reply = model_answer(request, proposals())
      let assert Ok(NeedTools(batch)) = advance(state, reply)

      // Act
      let actual = get_request_input(batch)

      // Assert
      actual
      |> should
      |> be_equal(ToolBatch(
        [
          ToolProposal("a", "greet", string("Sam")),
          ToolProposal("b", "greet", string("Lee")),
        ],
        get_request_input(request).tools,
      ))
      |> or_fail_with(
        "Expected the operation to present the complete ordered proposals and tool definitions",
      )
    }),
    it("reject an earlier model response during the tool step", fn() {
      // Arrange
      let state = greeting()
      let assert Ok(NeedModel(request)) = get_plan(state)
      let reply = model_answer(request, proposals())
      let assert Ok(next) = apply_reply(state, reply)

      // Act
      let actual = apply_reply(next, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(WrongStep)))
      |> or_fail_with(
        "Expected the operation to reject an earlier model response during the tool step",
      )
    }),
    it("reject an answer created on a sibling tool branch", fn() {
      // Arrange
      let state = greeting()
      let assert Ok(NeedModel(request)) = get_plan(state)
      let reply = model_answer(request, proposals())
      let assert Ok(NeedTools(first)) = advance(state, reply)
      let other = ModelResponse(..proposals(), message_id: "different")
      let assert Ok(second) = apply_reply(state, model_answer(request, other))
      let foreign = create_reply(first, result: Ok(ToolBatchResult([])))

      // Act
      let actual = apply_reply(second, foreign)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(WrongBranch)))
      |> or_fail_with(
        "Expected the operation to reject an answer created on a sibling tool branch",
      )
    }),
    it("reject ambiguous proposal identifiers before dispatch", fn() {
      // Arrange
      let state = greeting()
      let assert Ok(NeedModel(request)) = get_plan(state)

      let answer =
        ModelResponse(..proposals(), parts: [
          ToolUse("a", "greet", string("Sam")),
          ToolUse("a", "other", string("Lee")),
        ])

      // Act
      let actual = advance(state, model_answer(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(IncompatibleAnswer)))
      |> or_fail_with(
        "Expected the operation to reject ambiguous proposal identifiers before dispatch",
      )
    }),
    it("reject a paused generation", fn() {
      // Arrange
      let state = create_state(assistant(), input: "Hello", reference: "turn")
      let assert Ok(NeedModel(request)) = get_plan(state)
      let answer =
        ModelResponse(..text_answer("partial"), stop: PausedByProvider)

      // Act
      let actual = advance(state, model_answer(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(IncompatibleAnswer)))
      |> or_fail_with("Expected the operation to reject a paused generation")
    }),
    it("reject a full context", fn() {
      // Arrange
      let state = create_state(assistant(), input: "Hello", reference: "turn")
      let assert Ok(NeedModel(request)) = get_plan(state)
      let answer = ModelResponse(..text_answer("partial"), stop: ContextFull)

      // Act
      let actual = advance(state, model_answer(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(IncompatibleAnswer)))
      |> or_fail_with("Expected the operation to reject a full context")
    }),
    it("reject truncated output", fn() {
      // Arrange
      let state = create_state(assistant(), input: "Hello", reference: "turn")
      let assert Ok(NeedModel(request)) = get_plan(state)
      let answer =
        ModelResponse(..text_answer("partial"), stop: OutputTokensReached)

      // Act
      let actual = advance(state, model_answer(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(IncompatibleAnswer)))
      |> or_fail_with("Expected the operation to reject truncated output")
    }),
    it("reject a missing final answer", fn() {
      // Arrange
      let state = create_state(assistant(), input: "Hello", reference: "turn")
      let assert Ok(NeedModel(request)) = get_plan(state)
      let answer = ModelResponse(..text_answer("partial"), parts: [])

      // Act
      let actual = advance(state, model_answer(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(IncompatibleAnswer)))
      |> or_fail_with("Expected the operation to reject a missing final answer")
    }),
    it("reject a tool request without a proposal", fn() {
      // Arrange
      let state = create_state(assistant(), input: "Hello", reference: "turn")
      let assert Ok(NeedModel(request)) = get_plan(state)
      let answer =
        ModelResponse(..text_answer("partial"), stop: ToolUseRequested)

      // Act
      let actual = advance(state, model_answer(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(IncompatibleAnswer)))
      |> or_fail_with(
        "Expected the operation to reject a tool request without a proposal",
      )
    }),
    it("reject a terminal answer containing a tool use", fn() {
      // Arrange
      let state = create_state(assistant(), input: "Hello", reference: "turn")
      let assert Ok(NeedModel(request)) = get_plan(state)
      let answer =
        ModelResponse(..text_answer("partial"), parts: proposals().parts)

      // Act
      let actual = advance(state, model_answer(request, answer))

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(IncompatibleAnswer)))
      |> or_fail_with(
        "Expected the operation to reject a terminal answer containing a tool use",
      )
    }),
    it("reject an empty answer to a pending batch", fn() {
      // Arrange
      let state = greeting()
      let assert Ok(NeedModel(request)) = get_plan(state)
      let assert Ok(next) =
        apply_reply(state, model_answer(request, proposals()))
      let assert Ok(NeedTools(batch)) = get_plan(next)
      let empty = create_reply(batch, result: Ok(ToolBatchResult([])))

      // Act
      let actual = apply_reply(next, empty)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(InvalidToolResults)))
      |> or_fail_with(
        "Expected the operation to reject an empty answer to a pending batch",
      )
    }),
    it("reject a missing result", fn() {
      // Arrange
      let state = batch_state()
      let reply = batch_reply(state, [first_result()])

      // Act
      let actual = apply_reply(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(InvalidToolResults)))
      |> or_fail_with("Expected the operation to reject a missing result")
    }),
    it("reject a duplicate result in place of its sibling", fn() {
      // Arrange
      let state = batch_state()
      let reply = batch_reply(state, [first_result(), first_result()])

      // Act
      let actual = apply_reply(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(InvalidToolResults)))
      |> or_fail_with(
        "Expected the operation to reject a duplicate result in place of its sibling",
      )
    }),
    it("reject a duplicate failure after a complete set", fn() {
      // Arrange
      let state = batch_state()
      let reply =
        batch_reply(state, [first_result(), second_result(), second_result()])

      // Act
      let actual = apply_reply(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(InvalidToolResults)))
      |> or_fail_with(
        "Expected the operation to reject a duplicate failure after a complete set",
      )
    }),
    it("reject a foreign call even when its tool name matches", fn() {
      // Arrange
      let state = batch_state()
      let reply =
        batch_reply(state, [
          first_result(),
          ToolResult("other", "greet", [], Failed),
        ])

      // Act
      let actual = apply_reply(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(InvalidToolResults)))
      |> or_fail_with(
        "Expected the operation to reject a foreign call even when its tool name matches",
      )
    }),
    it("reject a different tool using an expected call ID", fn() {
      // Arrange
      let state = batch_state()
      let reply =
        batch_reply(state, [
          first_result(),
          ToolResult("b", "different", [], Failed),
        ])

      // Act
      let actual = apply_reply(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(InvalidToolResults)))
      |> or_fail_with(
        "Expected the operation to reject a different tool using an expected call ID",
      )
    }),
    it("reject an unrelated denial", fn() {
      // Arrange
      let state = batch_state()
      let reply =
        batch_reply(state, [
          ToolResult("other", "greet", [], Denied("support", "refused")),
          second_result(),
        ])

      // Act
      let actual = apply_reply(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(InvalidToolResults)))
      |> or_fail_with("Expected the operation to reject an unrelated denial")
    }),
    it(
      "restore proposal order and preserve both the prompt and the assistant message",
      fn() {
        // Arrange
        let state = batch_state()
        let assert Ok(NeedModel(request)) = get_plan(greeting())
        let original = get_request_input(request)
        let reply = batch_reply(state, [second_result(), first_result()])

        // Act
        let actual = next_work(state, reply)

        // Assert
        actual
        |> should
        |> be_equal(
          ModelWork(..original, messages: [
            UserMessage([UserText("Greet both")]),
            AssistantMessage(proposals().parts),
            ToolResultMessage([first_result(), second_result()]),
          ]),
        )
        |> or_fail_with(
          "Expected the operation to restore proposal order and preserve both the prompt and the assistant message",
        )
      },
    ),
    it("leave the exact same request pending after an invalid batch", fn() {
      // Arrange
      let state = batch_state()
      let assert Ok(NeedTools(request)) = get_plan(state)
      let assert Error(Invalid(
        _,
        AgentError(_, _, InvalidStepReply(InvalidToolResults)),
      )) = apply_reply(state, batch_reply(state, [first_result()]))

      // Act
      let actual = get_plan(state)

      // Assert
      actual
      |> should
      |> be_equal(Ok(NeedTools(request)))
      |> or_fail_with(
        "Expected the operation to leave the exact same request pending after an invalid batch",
      )
    }),
    it("refuse replaying a complete batch on the next model request", fn() {
      // Arrange
      let state = batch_state()
      let reply = batch_reply(state, [first_result(), second_result()])
      let assert Ok(continued) = apply_reply(state, reply)

      // Act
      let actual = apply_reply(continued, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(WrongStep)))
      |> or_fail_with(
        "Expected the operation to refuse replaying a complete batch on the next model request",
      )
    }),
    it("refuse an old model reply when the model is requested again", fn() {
      // Arrange
      let original = greeting()
      let assert Ok(NeedModel(first)) = get_plan(original)
      let reply = model_answer(first, proposals())
      let assert Ok(state) = apply_reply(original, reply)
      let assert Ok(continued) =
        apply_reply(
          state,
          batch_reply(state, [first_result(), second_result()]),
        )

      // Act
      let actual = apply_reply(continued, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(WrongStep)))
      |> or_fail_with(
        "Expected the operation to refuse an old model reply when the model is requested again",
      )
    }),
    it("preserve the identity and data of denied and uncertain proposals", fn() {
      // Arrange
      let state = batch_state()
      let denied = ToolResult("a", "greet", [], Denied("ops", "policy"))
      let uncertain = ToolResult("b", "greet", [], OutcomeUnknown)
      let reply = batch_reply(state, [uncertain, denied])

      // Act
      let actual = next_work(state, reply).messages

      // Assert
      actual
      |> should
      |> be_equal([
        UserMessage([UserText("Greet both")]),
        AssistantMessage(proposals().parts),
        ToolResultMessage([denied, uncertain]),
      ])
      |> or_fail_with(
        "Expected the operation to preserve the identity and data of denied and uncertain proposals",
      )
    }),
    it(
      "restore a receipt and preserve an uncertain effect in proposal order",
      fn() {
        // Arrange
        let state = batch_state()
        let assert Ok(NeedTools(request)) = get_plan(state)
        let evidence = [
          UnconfirmedEffect("b", "greet"),
          RecordedResult(first_result()),
        ]

        // Act
        let assert Ok(reply) = interrupted_reply(request, evidence)
        let actual = next_work(state, reply).messages

        // Assert
        actual
        |> should
        |> be_equal([
          UserMessage([UserText("Greet both")]),
          AssistantMessage(proposals().parts),
          ToolResultMessage([
            first_result(),
            ToolResult("b", "greet", [], OutcomeUnknown),
          ]),
        ])
        |> or_fail_with(
          "Expected an unconfirmed dispatch to remain uncertain after cancellation",
        )
      },
    ),
    it(
      "attribute cancellation only to a proposal known to be undispatched",
      fn() {
        // Arrange
        let state = batch_state()
        let assert Ok(NeedTools(request)) = get_plan(state)
        let evidence = [
          NotDispatched("a", "greet", "lee", "stop"),
          RecordedResult(second_result()),
        ]

        // Act
        let assert Ok(reply) = interrupted_reply(request, evidence)
        let actual = next_work(state, reply).messages

        // Assert
        actual
        |> should
        |> be_equal([
          UserMessage([UserText("Greet both")]),
          AssistantMessage(proposals().parts),
          ToolResultMessage([
            ToolResult("a", "greet", [], Cancelled("lee", "stop")),
            second_result(),
          ]),
        ])
        |> or_fail_with(
          "Expected the undispatched call to retain its cancellation reason",
        )
      },
    ),
    it("reject a missing interruption record before preparing a reply", fn() {
      // Arrange
      let assert Ok(NeedTools(request)) = get_plan(batch_state())

      // Act
      let actual = interrupted_reply(request, [RecordedResult(first_result())])

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(InvalidToolResults)))
      |> or_fail_with(
        "Expected a missing observation to prevent reconstruction",
      )
    }),
    it("reject interruption evidence from a different tool", fn() {
      // Arrange
      let assert Ok(NeedTools(request)) = get_plan(batch_state())

      // Act
      let actual =
        interrupted_reply(request, [
          RecordedResult(first_result()),
          UnconfirmedEffect("b", "refund"),
        ])

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(InvalidToolResults)))
      |> or_fail_with("Expected an unrelated tool to prevent reconstruction")
    }),
    it("retain an individual cancellation in a complete batch", fn() {
      // Arrange
      let state = batch_state()
      let cancelled =
        ToolResult("b", "greet", [], Cancelled("lee", "no longer needed"))
      let reply = batch_reply(state, [first_result(), cancelled])

      // Act
      let actual = next_work(state, reply).messages

      // Assert
      actual
      |> should
      |> be_equal([
        UserMessage([UserText("Greet both")]),
        AssistantMessage(proposals().parts),
        ToolResultMessage([first_result(), cancelled]),
      ])
      |> or_fail_with(
        "Expected the operation to retain an individual cancellation in a complete batch",
      )
    }),
    it(
      "reject a complete answer created for a different branch with identical IDs",
      fn() {
        // Arrange
        let state = batch_state()
        let other =
          batch_reply(batch_state(), [first_result(), second_result()])

        // Act
        let actual = apply_reply(state, other)

        // Assert
        actual
        |> should
        |> be_equal(Error(mismatch(WrongBranch)))
        |> or_fail_with(
          "Expected the operation to reject a complete answer created for a different branch with identical IDs",
        )
      },
    ),
    it("finish a model turn after processing its tool proposals", fn() {
      // Arrange
      let state = batch_state()
      let assert Ok(continued) =
        apply_reply(
          state,
          batch_reply(state, [first_result(), second_result()]),
        )
      let assert Ok(NeedModel(request)) = get_plan(continued)

      // Act
      let actual =
        advance(continued, model_answer(request, text_answer("Greeted Sam")))

      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced("Greeted Sam")))
      |> or_fail_with(
        "Expected the operation to finish a model turn after processing its tool proposals",
      )
    }),
  ])
}

fn unexpected_input(_value: String) -> String {
  panic as "The input formatter must not run on an invalid definition"
}

fn translation() -> #(State(Nil, String), Reply) {
  let state = create_state(assistant(), input: "Hello", reference: "source")
  let assert Ok(NeedModel(request)) = get_plan(state)
  let answer =
    create_text_reply(
      "Bonjour",
      message_id: "answer",
      usage: Usage(1, 2, 0, 0, 1, 0),
    )
  let reply = create_reply(request, result: Ok(answer))
  #(state, reply)
}

fn mismatch(reason: ReplyMismatch) -> Error(AgentError) {
  Invalid(
    "Step reply does not match the request",
    AgentError(None, None, InvalidStepReply(reason)),
  )
}

fn greeting() -> State(String, String) {
  let definition =
    agent(name: "greeting") |> model(scripted_model()) |> add_tool(echo_tool())
  create_state(definition, input: "Greet both", reference: "turn")
}

fn text_answer(text: String) -> ModelResponse {
  create_text_reply(
    text,
    message_id: "response",
    usage: Usage(1, 2, 0, 0, 1, 0),
  )
}

fn proposals() -> ModelResponse {
  ModelResponse(..text_answer(""), stop: ToolUseRequested, parts: [
    AssistantText("I will greet them."),
    ToolUse("a", "greet", string("Sam")),
    ToolUse("b", "greet", string("Lee")),
  ])
}

fn batch_state() -> State(String, String) {
  let state = greeting()
  let assert Ok(NeedModel(request)) = get_plan(state)
  let assert Ok(next) = apply_reply(state, model_answer(request, proposals()))
  next
}

fn batch_reply(
  state: State(String, String),
  results: List(ToolResult),
) -> Reply {
  let assert Ok(NeedTools(request)) = get_plan(state)
  create_reply(request, result: Ok(ToolBatchResult(results)))
}

fn next_work(state: State(String, String), reply: Reply) -> ModelWork {
  let assert Ok(NeedModel(request)) = advance(state, reply)
  get_request_input(request)
}

fn first_result() -> ToolResult {
  ToolResult("a", "greet", [ResultText("Hello Sam")], Succeeded)
}

fn second_result() -> ToolResult {
  ToolResult("b", "greet", [ResultText("Not available")], Failed)
}

fn structured_example() -> Agent(Nil, String, List(Int)) {
  agent(name: "totals")
  |> model(scripted_model())
  |> input(fn(value) { value })
  |> output(item_totals())
}

fn item_totals() -> Schema(List(Int)) {
  use values <- field("items", list_schema(item_amount()), "Items")
  build_schema(values)
}

fn item_amount() -> Schema(Int) {
  use amount <- field("amount", integer_schema(), "Amount")
  build_schema(amount)
}

fn private_hint(fault: Fault) -> Result(String, Error(AgentError)) {
  case fault {
    SchemaFault([Field("items"), Index(0), Field("amount")], MissingField) ->
      Ok("Supply the first amount")
    _ -> Error(mismatch(IncompatibleAnswer))
  }
}

fn missing_amount(plan: Plan(List(Int))) -> Reply {
  let assert NeedModel(request) = plan
  model_answer(request, text_answer("{\"items\":[{}]}"))
}

fn totals_state() -> State(Nil, List(Int)) {
  create_state(structured_example(), input: "amount", reference: "typed")
}
