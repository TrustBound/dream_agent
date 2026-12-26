import dream_access.{create_agent_ref}
import dream_agent/agent.{agent}
import dream_agent/application.{
  Admitted, Applied, Handler, Interrupted, Invocation, Journal, Outstanding,
  Receipt, Recorded, Waiting, create_application,
}
import dream_agent/config.{
  Codec, Definition, Pin, add_agent, create_config, find_active_pin,
  validate_config,
}
import dream_agent/error.{AgentError, agent_error_to_dream_error}
import dream_agent/failure.{WorkflowChanged}
import dream_agent/identity.{DefinitionVersion, RunId}
import dream_agent/outcome.{WorkflowFailed}
import dream_agent/turn.{NeedStage, create_state, get_plan, get_request_input}
import dream_agent/worker.{
  HeapWords, WorkerFailed, WorkerPolicy, create_memory_budget,
}
import dream_agent/workflow.{StepKey}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil}
import gleam/dynamic/decode.{int as decode_int, string as decode_string}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/int.{to_string}
import gleam/json.{int, string}
import gleam/option.{None, Some}
import snippets/record_function.{add_count, bind_count, count, register_count}

pub fn tests() -> TestSuite {
  describe("Recorded application functions", [
    it("attach a registered function to an agent", fn() {
      // Arrange
      let assert Some(operation) =
        create_application(calculate, definition: definition(), describe: label)
      let reference = create_agent_ref(max)
      let child = bind_count(operation, reference)
      let assert Ok(registry) =
        create_config()
        |> add_agent(child, definition: definition())
        |> validate_config
      let root = agent(name: "root") |> add_count(operation, reference)
      let state = create_state(root, input: "order", reference: "example")
      let pin = Pin(reference, definition().version)
      // Act
      let assert Ok(NeedStage(request)) = get_plan(state)
      let actual = #(
        get_request_input(request).key,
        find_active_pin(reference, registry),
      )
      // Assert
      actual
      |> should
      |> be_equal(#("1", Ok(pin)))
      |> or_fail_with("Expected a typed, registered child stage")
    }),
    it("record the handler, display and exact JSON result", fn() {
      // Arrange
      let events = new_subject()
      let assert Some(operation) =
        create_application(calculate, definition: definition(), describe: label)
      let store =
        Journal(admit, fn(receipt) {
          send(events, receipt)
          Ok(Nil)
        })
      // Act
      let result = count(operation, key(), "order", store, policy())
      let actual = #(result, receive_forever(events))
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Applied(42)),
        Receipt(invocation("calculate"), "items 42", "42"),
      ))
      |> or_fail_with("Expected the real name and separate exact result")
    }),
    it("recover without running the handler or display callback again", fn() {
      // Arrange
      let assert Some(operation) =
        create_application(
          unexpected,
          definition: definition(),
          describe: label,
        )
      let store =
        Journal(
          fn(call) { Ok(Recorded(Receipt(call, "private", "42"))) },
          reject_save,
        )
      // Act
      let actual = count(operation, key(), "order", store, policy())
      // Assert
      actual
      |> should
      |> be_equal(Ok(Applied(42)))
      |> or_fail_with("Expected the committed integer without execution")
    }),
    it("reject a receipt for another input", fn() {
      // Arrange
      let assert Some(operation) =
        create_application(calculate, definition: definition(), describe: label)
      let store =
        Journal(
          fn(_) {
            Ok(Recorded(Receipt(invocation("calculate"), "items 42", "42")))
          },
          reject_save,
        )
      // Act
      let actual = count(operation, key(), "other", store, policy())
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            Some(RunId(nil)),
            None,
            WorkflowFailed(WorkflowChanged("count")),
          )),
        ),
      )
      |> or_fail_with("Expected input drift to leave the step paused")
    }),
    it("preserve an outstanding invocation", fn() {
      // Arrange
      let assert Some(operation) = register_count(definition())
      let store = Journal(fn(_) { Ok(Outstanding) }, reject_save)
      // Act
      let actual = count(operation, key(), "order", store, policy())
      // Assert
      actual
      |> should
      |> be_equal(Ok(Waiting))
      |> or_fail_with("Expected no second dispatch")
    }),
    it("retain an interrupted attempt without recording success", fn() {
      // Arrange
      let assert Some(operation) =
        create_application(
          unexpected,
          definition: definition(),
          describe: label,
        )
      let store = Journal(admit, reject_save)
      // Act
      let actual = count(operation, key(), "order", store, policy())
      // Assert
      actual
      |> should
      |> be_equal(Ok(Interrupted(WorkerFailed)))
      |> or_fail_with("Expected the isolated failure")
    }),
    it("reject an anonymous handler without captures", fn() {
      // Arrange
      let schema = definition()
      // Act
      let actual =
        create_application(fn(_) { 42 }, definition: schema, describe: label)
      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with("Expected no anonymous registration")
    }),
    it("reject an anonymous handler with captured state", fn() {
      // Arrange
      let events = new_subject()
      // Act
      let actual =
        create_application(
          fn(value) {
            send(events, value)
            42
          },
          definition: definition(),
          describe: label,
        )
      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with("Expected no capturing registration")
    }),
  ])
}

fn definition() {
  Definition(
    DefinitionVersion("v1"),
    Codec(string, decode_string),
    Codec(int, decode_int),
  )
}

fn key() {
  StepKey(
    "red",
    RunId(nil),
    Pin(create_agent_ref(max), DefinitionVersion("parent")),
    "count",
  )
}

fn invocation(name) {
  Invocation(
    key(),
    Handler("dream_agent@application_test", name),
    DefinitionVersion("v1"),
    "\"order\"",
  )
}

fn calculate(_: String) -> Int {
  42
}

fn unexpected(_: String) -> Int {
  panic as "unexpected execution"
}

fn label(n) {
  "items " <> to_string(n)
}

fn admit(_) {
  Ok(Admitted)
}

fn reject_save(_) {
  panic as "unexpected save"
}

fn policy() {
  let assert Some(budget) = create_memory_budget(HeapWords(100_000))
  WorkerPolicy(budget, None)
}
