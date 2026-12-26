import dream_access.{create_agent_ref}
import dream_agent/agent.{agent, create_binding, model, output}
import dream_agent/application.{
  type Receipt, Admitted, Applied, Journal, Recorded, create_application,
  run_application_step, update,
}
import dream_agent/config.{Codec, Definition, Pin, add_route}
import dream_agent/error.{AgentError}
import dream_agent/failure.{MissingExecution}
import dream_agent/identity.{DefinitionVersion, RunId}
import dream_agent/mock_model.{create_text_reply}
import dream_agent/outcome.{ConfigInvalid, StoredOutputInvalid}
import dream_agent/provider.{Model, ModelOptions}
import dream_agent/schema.{integer_schema}
import dream_agent/turn.{
  NeedModel, NeedStage, Produced, StageResult, apply_reply, create_reply,
  create_state, get_plan, get_request_input,
}
import dream_agent/usage.{Usage}
import dream_agent/worker.{HeapWords, WorkerPolicy, create_memory_budget}
import dream_agent/workflow.{StepKey}
import dream_errors.{Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil}
import gleam/dynamic/decode.{field, success}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/int
import gleam/json.{object, parse, string, to_string}
import gleam/option.{None, Some}
import snippets/update_report.{update_report}

pub fn tests() -> TestSuite {
  describe("Typed model updates", [
    it("preserve both inputs and replay a committed update", fn() {
      // Arrange
      let operation = operation()
      let staged = prepare()
      let assert Ok(NeedStage(request)) = get_plan(staged)
      let work = get_request_input(request)
      let assert Ok(pair) = parse(to_string(work.input), decoder())
      let events = new_subject()
      let journal =
        Journal(fn(_) { Ok(Admitted) }, fn(receipt) {
          send(events, receipt)
          Ok(Nil)
        })
      let assert Some(budget) = create_memory_budget(HeapWords(100_000))
      let policy = WorkerPolicy(budget, None)
      let key =
        StepKey(
          "red",
          RunId(nil),
          Pin(create_agent_ref(max), DefinitionVersion("parent")),
          work.key,
        )
      // Act
      let assert Ok(Applied(value)) =
        run_application_step(
          operation,
          key:,
          input: pair,
          journal:,
          policy:,
          override: None,
        )
      let receipt = receive_forever(events)
      let replay = Journal(fn(_) { Ok(Recorded(receipt)) }, reject_save)
      let recovered =
        run_application_step(
          operation,
          key:,
          input: pair,
          journal: replay,
          policy:,
          override: None,
        )
      let changed =
        run_application_step(
          operation,
          key:,
          input: #("another", 5),
          journal: replay,
          policy:,
          override: None,
        )
      let assert Error(_) = changed
      let answer = StageResult(work.definition, work.key, string(value))
      let assert Ok(done) =
        apply_reply(staged, create_reply(request, result: Ok(answer)))
      // Assert
      #(pair, recovered, get_plan(done))
      |> should
      |> be_equal(#(
        #("order", 5),
        Ok(Applied("order 5")),
        Ok(Produced("order 5")),
      ))
      |> or_fail_with("Expected the typed update and an identical receipt")
    }),
    it("reject an incompatible update result", fn() {
      // Arrange
      let state = prepare()
      let assert Ok(NeedStage(request)) = get_plan(state)
      let work = get_request_input(request)
      let wrong = StageResult(work.definition, work.key, json.int(7))
      // Act
      let result = apply_reply(state, create_reply(request, result: Ok(wrong)))
      // Assert
      let assert Error(Invalid(
        message,
        AgentError(_, _, StoredOutputInvalid(_)),
      )) = result
      message
      |> should
      |> be_equal("Invalid stored output")
      |> or_fail_with("Expected the precise failure")
    }),
    it("reject an update without a model reader", fn() {
      // Arrange
      let invalid =
        agent(name: "empty")
        |> output(integer_schema())
        |> update_report(operation(), create_agent_ref(max))
      // Act
      let result =
        get_plan(create_state(invalid, input: "order", reference: "draft"))
      // Assert
      let assert Error(Invalid(
        message,
        AgentError(_, _, ConfigInvalid(MissingExecution)),
      )) = result
      message
      |> should
      |> be_equal("Agent needs a model or a stage")
      |> or_fail_with("Expected the precise failure")
    }),
    it("reject a second update after a named stage", fn() {
      // Arrange
      let definition =
        Definition(
          DefinitionVersion("again"),
          Codec(encode_strings, field("value", decode.string, decode_pair)),
          Codec(string, decode.string),
        )
      let assert Some(operation) =
        create_application(join, definition:, describe: display)
      let invalid =
        writer()
        |> update(with: operation, reference: create_agent_ref(nil))
      // Act
      let result =
        get_plan(create_state(invalid, input: "order", reference: "draft"))
      // Assert
      let assert Error(Invalid(
        message,
        AgentError(_, _, ConfigInvalid(MissingExecution)),
      )) = result
      message
      |> should
      |> be_equal("Agent needs a model or a stage")
      |> or_fail_with("Expected no implicit second model")
    }),
    it("reject an update without route choices as a classifier", fn() {
      // Arrange
      let binding = create_binding(writer(), reference: create_agent_ref(nil))
      let codec = Codec(string, decode.string)
      // Act
      let result =
        agent(name: "root")
        |> add_route(
          using: binding,
          definition: Definition(DefinitionVersion("writer"), codec, codec),
          to: fn(_) { panic as "unexpected choice" },
        )
      // Assert
      let assert Error(Invalid(
        message,
        AgentError(_, _, ConfigInvalid(MissingExecution)),
      )) = result
      message
      |> should
      |> be_equal("Agent needs a model or a stage")
      |> or_fail_with("Expected the precise failure")
    }),
  ])
}

fn prepare() {
  let initial = create_state(writer(), input: "order", reference: "draft")
  let assert Ok(NeedModel(request)) = get_plan(initial)
  let answer =
    create_text_reply(
      "5",
      message_id: "response",
      usage: Usage(1, 2, 0, 0, 1, 0),
    )
  let assert Ok(staged) =
    apply_reply(initial, create_reply(request, result: Ok(answer)))
  staged
}

fn writer() {
  agent(name: "draft")
  |> model(Model("example", "local", ModelOptions([])))
  |> output(integer_schema())
  |> update_report(operation(), create_agent_ref(max))
}

fn operation() {
  let definition =
    Definition(
      DefinitionVersion("update"),
      Codec(encode, decoder()),
      Codec(string, decode.string),
    )
  let assert Some(operation) =
    create_application(report, definition:, describe: display)
  operation
}

fn display(value) {
  value
}

fn report(pair: #(String, Int)) {
  pair.0 <> " " <> int.to_string(pair.1)
}

fn encode(pair: #(String, Int)) {
  object([#("order", string(pair.0)), #("count", json.int(pair.1))])
}

fn decoder() {
  use order <- field("order", decode.string)
  use count <- field("count", decode.int)
  success(#(order, count))
}

fn reject_save(_: Receipt) {
  panic as "unexpected second save"
}

fn join(pair: #(String, String)) {
  pair.0 <> pair.1
}

fn encode_strings(pair: #(String, String)) {
  object([#("value", string(pair.0)), #("report", string(pair.1))])
}

fn decode_pair(value) {
  use report <- field("report", decode.string)
  success(#(value, report))
}
