//// Standalone stages and input requests carry their answer contracts.

import dream_access.{
  Action, Actor, Deny, ForPerson, Principal, authorize_action, rules,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{Overloaded}
import dream_agent/identity.{DefinitionVersion}
import dream_agent/outcome.{
  type ReplyMismatch, IncompatibleAnswer, InvalidStepReply, ProviderFailed,
  WrongBranch, WrongStep,
}
import dream_agent/schema.{
  enum_schema, integer_schema, parse_input, schema_to_json, string_schema,
}
import dream_agent/turn.{
  type StageWork, InputAnswer, InputRequest, NeedInput, NeedStage, Produced,
  StageResult, StageWork, apply_reply, create_input_state, create_reply,
  create_stage_state, get_plan, get_request_input,
}
import dream_errors.{type Error, Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/json.{int, null, string}
import gleam/option.{None}
import snippets/advance.{advance}
import snippets/order_question.{order_question}
import snippets/order_stage.{order_stage}

type Operation {
  Edit
}

pub fn tests() -> TestSuite {
  describe("Typed stage and input replies", [
    it("retain the version and operation in the stage request", fn() {
      // Arrange
      let state = order_stage(1182, reference: "run")
      let assert Ok(NeedStage(request)) = get_plan(state)

      // Act
      let actual = get_request_input(request)

      // Assert
      actual
      |> should
      |> be_equal(work())
      |> or_fail_with(
        "Expected the operation to retain the version and operation in the stage request",
      )
    }),
    it("produce the stage value using the pinned reader", fn() {
      // Arrange
      let state = order_stage(1182, reference: "run")
      let assert Ok(NeedStage(request)) = get_plan(state)
      let reply =
        create_reply(
          request,
          result: Ok(StageResult(
            DefinitionVersion("orders-v1"),
            "lookup",
            string("shipped"),
          )),
        )

      // Act
      let actual = advance(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced("shipped")))
      |> or_fail_with(
        "Expected the operation to produce the stage value using the pinned reader",
      )
    }),
    it("reject a stale version before parsing a malformed value", fn() {
      // Arrange
      let state = order_stage(1182, reference: "run")
      let assert Ok(NeedStage(request)) = get_plan(state)
      let reply =
        create_reply(
          request,
          result: Ok(StageResult(
            DefinitionVersion("older"),
            "lookup",
            int(1182),
          )),
        )

      // Act
      let actual = apply_reply(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(IncompatibleAnswer)))
      |> or_fail_with(
        "Expected the operation to reject a stale version before parsing a malformed value",
      )
    }),
    it("reject a different step in the same definition", fn() {
      // Arrange
      let state = order_stage(1182, reference: "run")
      let assert Ok(NeedStage(request)) = get_plan(state)
      let reply =
        create_reply(
          request,
          result: Ok(StageResult(
            DefinitionVersion("orders-v1"),
            "cancel",
            string("shipped"),
          )),
        )

      // Act
      let actual = apply_reply(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(IncompatibleAnswer)))
      |> or_fail_with(
        "Expected the operation to reject a different step in the same definition",
      )
    }),
    it("reject a value outside the registered stage schema", fn() {
      // Arrange
      let state = order_stage(1182, reference: "run")
      let assert Ok(NeedStage(request)) = get_plan(state)
      let assert Error(reason) = parse_input("1182", using: string_schema())
      let reply =
        create_reply(
          request,
          result: Ok(StageResult(
            DefinitionVersion("orders-v1"),
            "lookup",
            int(1182),
          )),
        )

      // Act
      let actual = apply_reply(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(reason))
      |> or_fail_with(
        "Expected the operation to reject a value outside the registered stage schema",
      )
    }),
    it("reject rebinding to a different codec on the same definition", fn() {
      // Arrange
      let state = order_stage(1182, reference: "run")
      let assert Ok(NeedStage(request)) = get_plan(state)
      let reply =
        create_reply(
          request,
          result: Ok(StageResult(
            DefinitionVersion("orders-v1"),
            "lookup",
            string("shipped"),
          )),
        )
      let other =
        create_stage_state(work(), output: integer_schema(), reference: "run")

      // Act
      let actual = apply_reply(other, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(WrongBranch)))
      |> or_fail_with(
        "Expected the operation to reject rebinding to a different codec on the same definition",
      )
    }),
    it("reject a second submission after the stage has finished", fn() {
      // Arrange
      let state = order_stage(1182, reference: "run")
      let assert Ok(NeedStage(request)) = get_plan(state)
      let reply =
        create_reply(
          request,
          result: Ok(StageResult(
            DefinitionVersion("orders-v1"),
            "lookup",
            string("shipped"),
          )),
        )
      let assert Ok(done) = apply_reply(state, reply)

      // Act
      let actual = apply_reply(done, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(WrongStep)))
      |> or_fail_with(
        "Expected the operation to reject a second submission after the stage has finished",
      )
    }),
    it("retain a stage failure from the driver", fn() {
      // Arrange
      let state = order_stage(1182, reference: "run")
      let assert Ok(NeedStage(request)) = get_plan(state)
      let reason =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ProviderFailed("lookup", Overloaded),
        ))
      let reply = create_reply(request, result: Error(reason))

      // Act
      let actual = apply_reply(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(reason))
      |> or_fail_with(
        "Expected the operation to retain a stage failure from the driver",
      )
    }),
    it("fail before dispatch on a broken stage schema", fn() {
      // Arrange
      let broken = enum_schema(#("same", True), [#("same", False)])
      let assert Error(reason) = schema_to_json(broken)
      let state = create_stage_state(work(), output: broken, reference: "run")

      // Act
      let actual = get_plan(state)

      // Assert
      actual
      |> should
      |> be_equal(Error(reason))
      |> or_fail_with(
        "Expected the operation to fail before dispatch on a broken stage schema",
      )
    }),
    it("show the same answer schema that the question will enforce", fn() {
      // Arrange
      let state = order_question(reference: "run")
      let assert Ok(NeedInput(request)) = get_plan(state)
      let assert Ok(format) = schema_to_json(integer_schema())

      // Act
      let actual = get_request_input(request)

      // Assert
      actual
      |> should
      |> be_equal(InputRequest("Which order?", format))
      |> or_fail_with(
        "Expected the operation to show the same answer schema that the question will enforce",
      )
    }),
    it("return the answer as typed data", fn() {
      // Arrange
      let state = order_question(reference: "run")
      let assert Ok(NeedInput(request)) = get_plan(state)
      let reply = create_reply(request, result: Ok(InputAnswer(int(1182))))

      // Act
      let actual = advance(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced(1182)))
      |> or_fail_with(
        "Expected the operation to return the answer as typed data",
      )
    }),
    it("retain the schema cause for invalid input data", fn() {
      // Arrange
      let state = order_question(reference: "run")
      let assert Ok(NeedInput(request)) = get_plan(state)
      let assert Error(reason) = parse_input("null", using: integer_schema())
      let reply = create_reply(request, result: Ok(InputAnswer(null())))

      // Act
      let actual = apply_reply(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(reason))
      |> or_fail_with(
        "Expected the operation to retain the schema cause for invalid input data",
      )
    }),
    it("fail before asking a question with a broken schema", fn() {
      // Arrange
      let broken = enum_schema(#("same", True), [#("same", False)])
      let assert Error(reason) = schema_to_json(broken)
      let state =
        create_input_state(question: "Choose", answer: broken, reference: "run")

      // Act
      let actual = get_plan(state)

      // Assert
      actual
      |> should
      |> be_equal(Error(reason))
      |> or_fail_with(
        "Expected the operation to fail before asking a question with a broken schema",
      )
    }),
    it("reject the answer to a different question of the same type", fn() {
      // Arrange
      let state = order_question(reference: "run")
      let assert Ok(NeedInput(request)) = get_plan(state)
      let reply = create_reply(request, result: Ok(InputAnswer(int(1182))))
      let other =
        create_input_state(
          question: "How many?",
          answer: integer_schema(),
          reference: "run",
        )

      // Act
      let actual = apply_reply(other, reply)

      // Assert
      actual
      |> should
      |> be_equal(Error(mismatch(WrongBranch)))
      |> or_fail_with(
        "Expected the operation to reject the answer to a different question of the same type",
      )
    }),
    it("keep an input answer separate from an authorization verdict", fn() {
      // Arrange
      let actor = Actor(ForPerson(Principal("lee", "studio", [])), [])
      let policy = rules()
      let state =
        create_input_state(
          question: "Proceed?",
          answer: string_schema(),
          reference: "run",
        )
      let assert Ok(NeedInput(request)) = get_plan(state)
      let reply = create_reply(request, result: Ok(InputAnswer(string("yes"))))
      let assert Ok(Produced("yes")) = advance(state, reply)

      // Act
      let actual = authorize_action(policy, actor, Action(Edit, "studio", None))

      // Assert
      actual
      |> should
      |> be_equal(Deny("Add an allow rule for this authority and operation."))
      |> or_fail_with(
        "Expected the operation to keep an input answer separate from an authorization verdict",
      )
    }),
    it(
      "reject an input answer sent to a stage using the same execution name",
      fn() {
        // Arrange
        let state = order_question(reference: "run")
        let assert Ok(NeedInput(request)) = get_plan(state)
        let reply = create_reply(request, result: Ok(InputAnswer(int(1182))))
        let other = order_stage(1182, reference: "run")

        // Act
        let actual = apply_reply(other, reply)

        // Assert
        actual
        |> should
        |> be_equal(Error(mismatch(WrongBranch)))
        |> or_fail_with(
          "Expected the operation to reject an input answer sent to a stage using the same execution name",
        )
      },
    ),
  ])
}

fn work() -> StageWork {
  StageWork(DefinitionVersion("orders-v1"), "lookup", "order_status", int(1182))
}

fn mismatch(reason: ReplyMismatch) -> Error(AgentError) {
  Invalid(
    "Step reply does not match the request",
    AgentError(None, None, InvalidStepReply(reason)),
  )
}
