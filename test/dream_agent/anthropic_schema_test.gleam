//// Check Messages wire compatibility through the public tool and step APIs.

import dream_agent/agent.{type Agent, add_tool, agent, get_tools, model, output}
import dream_agent/anthropic.{create_anthropic_model, serialize_request}
import dream_agent/anthropic_stream_test.{lookup_chunks, structured_chunks}
import dream_agent/anthropic_test.{request}
import dream_agent/error.{AgentError}
import dream_agent/failure.{
  DuplicateChoice, Field, MissingField, SchemaFault, UnexpectedField, WrongType,
}
import dream_agent/message.{AssistantText, ResultText}
import dream_agent/outcome.{
  AnswerInvalid, ConfigInvalid, IncompatibleAnswer, InvalidStepReply,
}
import dream_agent/provider.{
  type ModelRequest, ModelRequest, ModelResponse, SchemaEnforcementFailed,
  ToolDefinition,
}
import dream_agent/schema.{
  build_schema, enum_schema, field, integer_schema, schema_to_json,
}
import dream_agent/tool.{
  type ToolCall, type ToolFailure, type ToolOutput, NotIdempotent, Returned,
  ToolContract, ToolOutput, get_contract, get_definition, run_tool,
  set_strict_input, text_output, tool,
}
import dream_agent/tool_test.{original_call, unexpected_write}
import dream_agent/turn.{
  type Reply, type State, NeedModel, NeedTools, Produced, ToolBatch,
  ToolProposal, create_reply, create_state, get_plan, get_request_input,
}
import dream_agent/usage.{Usage}
import dream_errors.{Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/dict.{new}
import gleam/dynamic/decode.{DecodeError}
import gleam/erlang/process.{new_subject}
import gleam/int
import gleam/json.{to_string}
import gleam/option.{None}
import snippets/advance.{advance}
import snippets/status_reader.{type Receipts}
import snippets/streamed_message.{streamed_message}
import snippets/strict_lookup.{strict_lookup}

pub fn tests() -> TestSuite {
  describe("Anthropic structured exchanges", [
    it(
      "send the declared output and strict input schemas alongside effort",
      fn() {
        // Arrange
        let input = prepare_request(orders())

        // Act
        let actual = serialize_request(input)

        // Assert
        actual
        |> should
        |> be_equal(Ok(
          "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,"
          <> "\"output_config\":{\"effort\":\"medium\""
          <> ",\"format\":{\"type\":\"json_schema\",\"schema\":{\"type\":\"object\",\"properties\":{\"count\":"
          <> "{\"description\":\"Units\",\"type\":\"integer\"}},\"required\":[\"count\"],\"additionalProperties\":false}}"
          <> "},\"tools\":[{\"name\":\"lookup\",\"description\":\"Look up an order\","
          <> "\"input_schema\":{\"type\":\"object\",\"properties\":{\"number\":{\"description\":\"Order number\",\"type\":\"integer\"}},"
          <> "\"required\":[\"number\"],\"additionalProperties\":false},\"strict\":true}"
          <> "]"
          <> ",\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"Look up\"}]}]}",
        ))
        |> or_fail_with(
          "Expected the operation to send the declared output and strict input schemas alongside effort",
        )
      },
    ),
    it(
      "leave an ordinary neighbor unchanged when only one tool requests strict input",
      fn() {
        // Arrange
        let assert Ok(shape) = schema_to_json(build_schema(Nil))
        let plain = ToolDefinition("clock", "Read time", shape)
        let prepared = prepare_request(orders())
        let assert [strict] = prepared.tools
        let input =
          ModelRequest(..prepared, output: None, tools: [strict, plain])

        // Act
        let actual = serialize_request(input)

        // Assert
        actual
        |> should
        |> be_equal(Ok(
          "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,"
          <> "\"output_config\":{\"effort\":\"medium\""
          <> "},\"tools\":[{\"name\":\"lookup\",\"description\":\"Look up an order\","
          <> "\"input_schema\":{\"type\":\"object\",\"properties\":{\"number\":{\"description\":\"Order number\",\"type\":\"integer\"}},"
          <> "\"required\":[\"number\"],\"additionalProperties\":false},\"strict\":true}"
          <> ",{\"name\":\"clock\",\"description\":\"Read time\",\"input_schema\":{\"type\":\"object\","
          <> "\"properties\":{},\"required\":[],\"additionalProperties\":false}}"
          <> "]"
          <> ",\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"Look up\"}]}]}",
        ))
        |> or_fail_with(
          "Expected the operation to leave an ordinary neighbor unchanged when only one tool requests strict input",
        )
      },
    ),
    it("send a structured output schema independently of tool support", fn() {
      // Arrange
      let input = ModelRequest(..prepare_request(orders()), tools: [])

      // Act
      let actual = serialize_request(input)

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"model\":\"sample\",\"max_tokens\":50,\"stream\":true,"
        <> "\"output_config\":{\"effort\":\"medium\""
        <> ",\"format\":{\"type\":\"json_schema\",\"schema\":{\"type\":\"object\",\"properties\":{\"count\":"
        <> "{\"description\":\"Units\",\"type\":\"integer\"}},\"required\":[\"count\"],\"additionalProperties\":false}}"
        <> "}"
        <> ",\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"Look up\"}]}]}",
      ))
      |> or_fail_with(
        "Expected the operation to send a structured output schema independently of tool support",
      )
    }),
    it(
      "preserve read-only and destination facts when strict mode is applied twice",
      fn() {
        // Arrange
        let operation = strict_lookup(read_order) |> set_strict_input

        // Act
        let actual = get_contract(operation)

        // Assert
        actual
        |> should
        |> be_equal(ToolContract(True, NotIdempotent, None, False))
        |> or_fail_with(
          "Expected the operation to preserve read-only and destination facts when strict mode is applied twice",
        )
      },
    ),
    it("retain definition errors when strict mode is requested", fn() {
      // Arrange
      let shape = enum_schema(#("one", 1), [#("one", 2)])
      let operation =
        tool(
          name: "invalid",
          description: "Invalid",
          input: shape,
          run: unexpected_write,
        )
        |> set_strict_input

      // Act
      let actual = get_definition(operation)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema definition",
          AgentError(None, None, ConfigInvalid(DuplicateChoice("one"))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to retain definition errors when strict mode is requested",
      )
    }),
    it("return a typed answer after fragmented structured text", fn() {
      // Arrange
      let chunks = structured_chunks("{\"cou", "nt\":42}", "end_turn")
      let #(state, reply) = prepare_answer(orders(), chunks)

      // Act
      let actual = advance(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Produced(42)))
      |> or_fail_with(
        "Expected the operation to return a typed answer after fragmented structured text",
      )
    }),
    it(
      "keep the path of a missing answer field when a strict tool is available",
      fn() {
        // Arrange
        let #(state, reply) =
          prepare_answer(orders(), structured_chunks("{", "}", "end_turn"))

        // Act
        let actual = advance(state, reply)

        // Assert
        actual
        |> should
        |> be_equal(
          Error(Invalid(
            "Invalid schema input",
            AgentError(
              None,
              None,
              AnswerInvalid(SchemaFault([Field("count")], MissingField)),
            ),
          )),
        )
        |> or_fail_with(
          "Expected the operation to keep the path of a missing answer field when a strict tool is available",
        )
      },
    ),
    it("reject a string where the final answer requires an integer", fn() {
      // Arrange
      let chunks = structured_chunks("{\"count\":", "\"42\"}", "end_turn")
      let #(state, reply) = prepare_answer(orders(), chunks)

      // Act
      let actual = advance(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault(
              [Field("count")],
              WrongType([DecodeError("Int", "String", [])]),
            )),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject a string where the final answer requires an integer",
      )
    }),
    it(
      "preserve provider enforcement failure and usage without releasing a proposed call",
      fn() {
        // Arrange
        let chunks =
          lookup_chunks("{\"number\":42}", "schema_enforcement_failed")

        // Act
        let actual = streamed_message(chunks, new_subject())

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(ModelResponse(
            "response",
            [],
            SchemaEnforcementFailed,
            Usage(7, 12, 0, 0, 1, 0),
            None,
            None,
          )),
        )
        |> or_fail_with(
          "Expected the operation to preserve provider enforcement failure and usage without releasing a proposed call",
        )
      },
    ),
    it("retain nonfinal private text on a provider enforcement failure", fn() {
      // Arrange
      let chunks = structured_chunks("b", "ad", "schema_enforcement_failed")

      // Act
      let actual = streamed_message(chunks, new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelResponse(
          "response",
          [AssistantText("bad")],
          SchemaEnforcementFailed,
          Usage(7, 12, 0, 0, 1, 0),
          None,
          None,
        )),
      )
      |> or_fail_with(
        "Expected the operation to retain nonfinal private text on a provider enforcement failure",
      )
    }),
    it("refuse even a decodable answer after failed enforcement", fn() {
      // Arrange
      let chunks =
        structured_chunks("{\"count\":", "42}", "schema_enforcement_failed")
      let #(state, reply) = prepare_answer(orders(), chunks)

      // Act
      let actual = advance(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Step reply does not match the request",
          AgentError(None, None, InvalidStepReply(IncompatibleAnswer)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to refuse even a decodable answer after failed enforcement",
      )
    }),
    it("refuse a matching JSON answer when the model refused the turn", fn() {
      // Arrange
      let chunks = structured_chunks("{\"count\":", "42}", "refusal")
      let #(state, reply) = prepare_answer(orders(), chunks)

      // Act
      let actual = advance(state, reply)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Step reply does not match the request",
          AgentError(None, None, InvalidStepReply(IncompatibleAnswer)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to refuse a matching JSON answer when the model refused the turn",
      )
    }),
    it(
      "keep an unexpected field in a streamed strict call away from the handler",
      fn() {
        // Arrange
        let definition = orders()
        let assert [operation] = get_tools(definition)
        let raw = lookup_arguments(definition, "{\"number\":42,\"force\":true}")

        // Act
        let actual = run_tool(operation, original_call(), new(), arguments: raw)

        // Assert
        actual
        |> should
        |> be_equal(
          Error(Invalid(
            "Invalid schema input",
            AgentError(
              None,
              None,
              AnswerInvalid(SchemaFault([Field("force")], UnexpectedField)),
            ),
          )),
        )
        |> or_fail_with(
          "Expected the operation to keep an unexpected field in a streamed strict call away from the handler",
        )
      },
    ),
    it(
      "stop malformed strict input at the typed reader before the handler",
      fn() {
        // Arrange
        let definition = orders()
        let assert [operation] = get_tools(definition)
        let raw = lookup_arguments(definition, "{\"number\":\"42\"}")

        // Act
        let actual = run_tool(operation, original_call(), new(), arguments: raw)

        // Assert
        actual
        |> should
        |> be_equal(
          Error(Invalid(
            "Invalid schema input",
            AgentError(
              None,
              None,
              AnswerInvalid(SchemaFault(
                [Field("number")],
                WrongType([DecodeError("Int", "String", [])]),
              )),
            ),
          )),
        )
        |> or_fail_with(
          "Expected the operation to stop malformed strict input at the typed reader before the handler",
        )
      },
    ),
    it(
      "give a valid streamed strict input to the explicitly invoked handler",
      fn() {
        // Arrange
        let operation = strict_lookup(read_order)
        let definition =
          agent(name: "lookup")
          |> model(create_anthropic_model("sample"))
          |> add_tool(operation)
        let raw = lookup_arguments(definition, "{\"number\":42}")

        // Act
        let actual =
          run_tool(operation, original_call(), "Order ", arguments: raw)

        // Assert
        actual
        |> should
        |> be_equal(Ok(Returned(ToolOutput([ResultText("Order 42")]))))
        |> or_fail_with(
          "Expected the operation to give a valid streamed strict input to the explicitly invoked handler",
        )
      },
    ),
  ])
}

fn orders() -> Agent(Receipts, String, Int) {
  let format = {
    use count <- field("count", integer_schema(), "Units")
    build_schema(count)
  }
  agent(name: "orders")
  |> model(create_anthropic_model("sample"))
  |> add_tool(strict_lookup(unexpected_write))
  |> output(format)
}

fn prepare_request(
  definition: Agent(services, String, answer),
) -> ModelRequest {
  let state = create_state(definition, input: "Look up", reference: "test")
  let assert Ok(NeedModel(step)) = get_plan(state)
  let plan = get_request_input(step)
  ModelRequest(
    ..request(plan.messages),
    model: plan.model,
    tools: plan.tools,
    output: plan.output,
    instructions: plan.instructions,
  )
}

fn prepare_answer(
  definition: Agent(services, String, answer),
  chunks: List(BitArray),
) -> #(State(services, answer), Reply) {
  let state = create_state(definition, input: "Look up", reference: "test")
  let assert Ok(NeedModel(step)) = get_plan(state)
  let assert Ok(response) = streamed_message(chunks, new_subject())
  #(state, create_reply(step, result: Ok(response)))
}

fn lookup_arguments(
  definition: Agent(services, String, answer),
  input: String,
) -> String {
  let #(state, reply) =
    prepare_answer(definition, lookup_chunks(input, "tool_use"))
  let assert Ok(NeedTools(batch)) = advance(state, reply)
  let assert ToolBatch([ToolProposal("provider-use", "lookup", arguments)], _) =
    get_request_input(batch)
  to_string(arguments)
}

fn read_order(
  number: Int,
  _call: ToolCall,
  service: String,
) -> Result(ToolOutput, ToolFailure) {
  Ok(text_output(service <> int.to_string(number)))
}
