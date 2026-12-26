import dream_access.{create_agent_ref}
import dream_agent/application.{
  Admitted, Journal, Outstanding, Recorded, create_application,
}
import dream_agent/check.{Continued, Declined, Pending, Refusal, Stopped}
import dream_agent/config.{Codec, Definition, Pin}
import dream_agent/error.{AgentError, agent_error_to_dream_error}
import dream_agent/identity.{DefinitionVersion, RunId}
import dream_agent/outcome.{Refused, RunChanged}
import dream_agent/worker.{
  HeapWords, WorkerFailed, WorkerPolicy, create_memory_budget,
}
import dream_agent/workflow.{StepKey}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, nil}
import gleam/dynamic/decode.{field, one_of, string as text, success}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/json.{object, string}
import gleam/option.{None, Some}
import snippets/check_document.{check_document}

pub fn tests() -> TestSuite {
  describe("Recorded checks", [
    it("continue with the accepted input after saving", fn() {
      // Arrange
      let events = new_subject()
      let store =
        Journal(admit, fn(receipt) {
          send(events, receipt.display)
          Ok(Nil)
        })
      let next = fn(value) { Ok(#(value, receive_forever(events))) }
      // Act
      let actual =
        check_document(rule(validate), "draft", key(), store, policy(), next)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Continued(#("draft", "accepted"))))
      |> or_fail_with("Expected the original input after admission")
    }),
    it("keep the recorded refusal on replay without advancing", fn() {
      // Arrange
      let events = new_subject()
      let store =
        Journal(admit, fn(receipt) {
          send(events, receipt)
          Ok(Nil)
        })
      let operation = rule(validate)
      // Act
      let original =
        check_document(operation, "closed", key(), store, policy(), unexpected)
      let receipt = receive_forever(events)
      let replay = Journal(fn(_) { Ok(Recorded(receipt)) }, unexpected)
      let restored =
        check_document(operation, "closed", key(), replay, policy(), unexpected)
      let actual = #(original, receipt.display, receipt.body, restored)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Declined(Refused("closed"))),
        "refused",
        "{\"refused\":\"closed\"}",
        Ok(Declined(Refused("closed"))),
      ))
      |> or_fail_with("Expected a refusal without calling the next stage")
    }),
    it("retain the pending step", fn() {
      // Arrange
      let store = Journal(fn(_) { Ok(Outstanding) }, unexpected)
      // Act
      let actual =
        check_document(
          rule(validate),
          "draft",
          key(),
          store,
          policy(),
          unexpected,
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok(Pending))
      |> or_fail_with("Expected no continuation")
    }),
    it("preserve a worker failure separately from a refusal", fn() {
      // Arrange
      let store = Journal(admit, unexpected)
      // Act
      let actual =
        check_document(
          rule(broken),
          "draft",
          key(),
          store,
          policy(),
          unexpected,
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok(Stopped(WorkerFailed)))
      |> or_fail_with("Expected the worker failure")
    }),
    it("propagate a refused store commit without advancing", fn() {
      // Arrange
      let reason =
        agent_error_to_dream_error(AgentError(None, None, RunChanged))
      let store = Journal(admit, fn(_) { Error(reason) })
      // Act
      let actual =
        check_document(
          rule(validate),
          "draft",
          key(),
          store,
          policy(),
          unexpected,
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(reason))
      |> or_fail_with("Expected a storage failure")
    }),
  ])
}

fn rule(operation) {
  let definition =
    Definition(
      DefinitionVersion("rule"),
      Codec(string, text),
      Codec(encode, decoder()),
    )
  let assert Some(rule) =
    create_application(operation, definition:, describe: display)
  rule
}

fn validate(value) {
  case value {
    "closed" -> Error(Refusal("closed"))
    _ -> Ok(value)
  }
}

fn broken(_) {
  panic as "handler failed"
}

fn unexpected(_) {
  panic as "unexpected call"
}

fn admit(_) {
  Ok(Admitted)
}

fn encode(result) {
  case result {
    Ok(value) -> object([#("accepted", string(value))])
    Error(Refusal(reason)) -> object([#("refused", string(reason))])
  }
}

fn display(result) {
  case result {
    Ok(_) -> "accepted"
    Error(_) -> "refused"
  }
}

fn decoder() {
  one_of(accepted(), [refused()])
}

fn accepted() {
  use value <- field("accepted", text)
  success(Ok(value))
}

fn refused() {
  use reason <- field("refused", text)
  success(Error(Refusal(reason)))
}

fn key() {
  StepKey(
    "red",
    RunId(nil),
    Pin(create_agent_ref(max), DefinitionVersion("parent")),
    "check",
  )
}

fn policy() {
  let assert Some(budget) = create_memory_budget(HeapWords(100_000))
  WorkerPolicy(budget, None)
}
