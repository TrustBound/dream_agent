//// Observe only the authorized model input and the unchanged journal.

import dream_access.{
  type AudienceAccess, Actor, ForPerson, Principal, allow, authorize_audience,
  permission, role, rules,
}
import dream_agent/agent.{agent, compact, get_compactions, model, validate_agent}
import dream_agent/compaction.{
  add_protected_tool, apply_compactions, create_result_compaction,
  validate_compactions,
}
import dream_agent/error.{type AgentError, AgentError}
import dream_agent/failure.{
  InvalidRecentCount, InvalidTokenMeasurement, InvalidTokenThreshold,
}
import dream_agent/history.{
  type History, type ReplyPart, type Selection, type Source, type Sourced,
  Exchange, Input, Original, Reply, Selection, Source, Sourced, Text,
  get_entries, get_messages, load_history,
}
import dream_agent/identity.{RunId, SessionId}
import dream_agent/message.{
  type Message, AssistantMessage, AssistantText, OutcomeUnknown, ResultImage,
  ResultText, Succeeded, ToolResult, ToolResultMessage, ToolUse, UserMessage,
  UserText,
}
import dream_agent/openai.{create_openai_model}
import dream_agent/outcome.{ConfigInvalid, RunNotFound}
import dream_errors.{type Error, Invalid, NotFound}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{nil, v5}
import gleam/json.{object}
import gleam/option.{None}
import gleam/set.{from_list}
import snippets/smaller_input.{smaller_input}

type Operation {
  Read
}

pub fn tests() -> TestSuite {
  describe("Clear old tool output", [
    it("keep a small body when its replacement would grow the input", fn() {
      // Act
      let actual =
        apply_compactions(
          view(),
          [create_result_compaction(4, 2)],
          count_tokens: growing,
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          UserMessage([UserText("check")]),
          AssistantMessage([
            AssistantText("looking"),
            ToolUse("one", "lookup", object([])),
            ToolUse("two", "keep", object([])),
          ]),
          ToolResultMessage([
            ToolResult(
              "one",
              "lookup",
              [ResultImage("image/png", <<1>>), ResultText("old")],
              OutcomeUnknown,
            ),
            ToolResult("two", "keep", marker(), Succeeded),
          ]),
          AssistantMessage([
            ToolUse("one", "lookup", object([])),
            ToolUse("three", "empty", object([])),
          ]),
          ToolResultMessage([
            ToolResult("one", "lookup", [ResultText("latest")], Succeeded),
            ToolResult("three", "empty", [], Succeeded),
          ]),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to keep a small body when its replacement would grow the input",
      )
    }),
    it("keep the recent suffix and protected tool across parallel calls", fn() {
      // Act
      let actual =
        smaller_input(view(), agent(name: "worker"), 4, 2, "keep", large)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          UserMessage([UserText("check")]),
          AssistantMessage([
            AssistantText("looking"),
            ToolUse("one", "lookup", object([])),
            ToolUse("two", "keep", object([])),
          ]),
          ToolResultMessage([
            ToolResult("one", "lookup", marker(), OutcomeUnknown),
            ToolResult("two", "keep", [ResultText("detail")], Succeeded),
          ]),
          AssistantMessage([
            ToolUse("one", "lookup", object([])),
            ToolUse("three", "empty", object([])),
          ]),
          ToolResultMessage([
            ToolResult("one", "lookup", [ResultText("latest")], Succeeded),
            ToolResult("three", "empty", [], Succeeded),
          ]),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to keep the recent suffix and protected tool across parallel calls",
      )
    }),
    it("clear the oldest body first and stop at the trigger", fn() {
      // Act
      let actual =
        apply_compactions(
          view(),
          [create_result_compaction(4, 0)],
          count_tokens: measure,
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          UserMessage([UserText("check")]),
          AssistantMessage([
            AssistantText("looking"),
            ToolUse("one", "lookup", object([])),
            ToolUse("two", "keep", object([])),
          ]),
          ToolResultMessage([
            ToolResult("one", "lookup", marker(), OutcomeUnknown),
            ToolResult("two", "keep", [ResultText("detail")], Succeeded),
          ]),
          AssistantMessage([
            ToolUse("one", "lookup", object([])),
            ToolUse("three", "empty", object([])),
          ]),
          ToolResultMessage([
            ToolResult("one", "lookup", [ResultText("latest")], Succeeded),
            ToolResult("three", "empty", [], Succeeded),
          ]),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to clear the oldest body first and stop at the trigger",
      )
    }),
    it("keep a suffix inside a parallel group", fn() {
      // Act
      let actual =
        apply_compactions(
          view(),
          [create_result_compaction(4, 3)],
          count_tokens: large,
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          UserMessage([UserText("check")]),
          AssistantMessage([
            AssistantText("looking"),
            ToolUse("one", "lookup", object([])),
            ToolUse("two", "keep", object([])),
          ]),
          ToolResultMessage([
            ToolResult("one", "lookup", marker(), OutcomeUnknown),
            ToolResult("two", "keep", [ResultText("detail")], Succeeded),
          ]),
          AssistantMessage([
            ToolUse("one", "lookup", object([])),
            ToolUse("three", "empty", object([])),
          ]),
          ToolResultMessage([
            ToolResult("one", "lookup", [ResultText("latest")], Succeeded),
            ToolResult("three", "empty", [], Succeeded),
          ]),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to keep a suffix inside a parallel group",
      )
    }),
    it("count empty observations toward the protected suffix", fn() {
      // Act
      let actual =
        apply_compactions(
          view(),
          [create_result_compaction(4, 1)],
          count_tokens: large,
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          UserMessage([UserText("check")]),
          AssistantMessage([
            AssistantText("looking"),
            ToolUse("one", "lookup", object([])),
            ToolUse("two", "keep", object([])),
          ]),
          ToolResultMessage([
            ToolResult("one", "lookup", marker(), OutcomeUnknown),
            ToolResult("two", "keep", marker(), Succeeded),
          ]),
          AssistantMessage([
            ToolUse("one", "lookup", object([])),
            ToolUse("three", "empty", object([])),
          ]),
          ToolResultMessage([
            ToolResult("one", "lookup", marker(), Succeeded),
            ToolResult("three", "empty", [], Succeeded),
          ]),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to count empty observations toward the protected suffix",
      )
    }),
    it("preserve each occurrence of a repeated call ID and its outcome", fn() {
      // Act
      let actual =
        apply_compactions(
          view(),
          [create_result_compaction(4, 0)],
          count_tokens: large,
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          UserMessage([UserText("check")]),
          AssistantMessage([
            AssistantText("looking"),
            ToolUse("one", "lookup", object([])),
            ToolUse("two", "keep", object([])),
          ]),
          ToolResultMessage([
            ToolResult("one", "lookup", marker(), OutcomeUnknown),
            ToolResult("two", "keep", marker(), Succeeded),
          ]),
          AssistantMessage([
            ToolUse("one", "lookup", object([])),
            ToolUse("three", "empty", object([])),
          ]),
          ToolResultMessage([
            ToolResult("one", "lookup", marker(), Succeeded),
            ToolResult("three", "empty", [], Succeeded),
          ]),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to preserve each occurrence of a repeated call ID and its outcome",
      )
    }),
    it("protect named tools across separate turns", fn() {
      // Arrange
      let policy =
        create_result_compaction(4, 0) |> add_protected_tool("lookup")

      // Act
      let actual = apply_compactions(view(), [policy], count_tokens: large)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          UserMessage([UserText("check")]),
          AssistantMessage([
            AssistantText("looking"),
            ToolUse("one", "lookup", object([])),
            ToolUse("two", "keep", object([])),
          ]),
          ToolResultMessage([
            ToolResult(
              "one",
              "lookup",
              [ResultImage("image/png", <<1>>), ResultText("old")],
              OutcomeUnknown,
            ),
            ToolResult("two", "keep", marker(), Succeeded),
          ]),
          AssistantMessage([
            ToolUse("one", "lookup", object([])),
            ToolUse("three", "empty", object([])),
          ]),
          ToolResultMessage([
            ToolResult("one", "lookup", [ResultText("latest")], Succeeded),
            ToolResult("three", "empty", [], Succeeded),
          ]),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to protect named tools across separate turns",
      )
    }),
    it("preserve configured rule order through the agent builder", fn() {
      // Arrange
      let a = create_result_compaction(5, 2)
      let b = create_result_compaction(4, 1)
      let configured = agent(name: "worker") |> compact(a) |> compact(b)

      // Act
      let actual = get_compactions(configured)

      // Assert
      actual
      |> should
      |> be_equal([a, b])
      |> or_fail_with(
        "Expected the operation to preserve configured rule order through the agent builder",
      )
    }),
    it("avoid repeated replacements under a second rule", fn() {
      // Arrange
      let a = create_result_compaction(4, 3)
      let b = create_result_compaction(4, 2)

      // Act
      let actual = apply_compactions(view(), [a, b], count_tokens: large)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          UserMessage([UserText("check")]),
          AssistantMessage([
            AssistantText("looking"),
            ToolUse("one", "lookup", object([])),
            ToolUse("two", "keep", object([])),
          ]),
          ToolResultMessage([
            ToolResult("one", "lookup", marker(), OutcomeUnknown),
            ToolResult("two", "keep", marker(), Succeeded),
          ]),
          AssistantMessage([
            ToolUse("one", "lookup", object([])),
            ToolUse("three", "empty", object([])),
          ]),
          ToolResultMessage([
            ToolResult("one", "lookup", [ResultText("latest")], Succeeded),
            ToolResult("three", "empty", [], Succeeded),
          ]),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to avoid repeated replacements under a second rule",
      )
    }),
    it("avoid applying a rule at the exact threshold", fn() {
      // Arrange
      let history = view()

      // Act
      let actual =
        apply_compactions(
          history,
          [create_result_compaction(8, 0)],
          count_tokens: large,
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(get_messages(history)))
      |> or_fail_with(
        "Expected the operation to avoid applying a rule at the exact threshold",
      )
    }),
    it("leave input alone without any compactions", fn() {
      // Arrange
      let history = view()

      // Act
      let actual = apply_compactions(history, [], count_tokens: failed)

      // Assert
      actual
      |> should
      |> be_equal(Ok(get_messages(history)))
      |> or_fail_with(
        "Expected the operation to leave input alone without any compactions",
      )
    }),
    it("skip measurement when the protected suffix covers every result", fn() {
      // Arrange
      let history = view()

      // Act
      let actual =
        apply_compactions(
          history,
          [create_result_compaction(4, 4)],
          count_tokens: failed,
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(get_messages(history)))
      |> or_fail_with(
        "Expected the operation to skip measurement when the protected suffix covers every result",
      )
    }),
    it("handle more protected results than exist", fn() {
      // Arrange
      let history = view()

      // Act
      let actual =
        apply_compactions(
          history,
          [create_result_compaction(4, 8)],
          count_tokens: failed,
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(get_messages(history)))
      |> or_fail_with(
        "Expected the operation to handle more protected results than exist",
      )
    }),
    it("leave the sourced evidence and bodies available after compaction", fn() {
      // Arrange
      let history = view()
      let original = get_entries(history)
      let assert Ok(_) =
        apply_compactions(
          history,
          [create_result_compaction(4, 0)],
          count_tokens: large,
        )

      // Act
      let actual = get_entries(history)

      // Assert
      actual
      |> should
      |> be_equal(original)
      |> or_fail_with(
        "Expected the operation to leave the sourced evidence and bodies available after compaction",
      )
    }),
    it("propagate a token counter failure", fn() {
      // Act
      let actual =
        apply_compactions(
          view(),
          [create_result_compaction(4, 0)],
          count_tokens: failed,
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Error(NotFound(
          "Counter unavailable",
          AgentError(None, None, RunNotFound),
        )),
      )
      |> or_fail_with(
        "Expected the operation to propagate a token counter failure",
      )
    }),
    it("return the original measurement error without a partial view", fn() {
      // Act
      let actual =
        apply_compactions(
          view(),
          [create_result_compaction(4, 0)],
          count_tokens: recount,
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Error(NotFound(
          "Counter unavailable",
          AgentError(None, None, RunNotFound),
        )),
      )
      |> or_fail_with(
        "Expected the operation to return the original measurement error without a partial view",
      )
    }),
    it("reject negative thresholds when validating a registered agent", fn() {
      // Arrange
      let worker =
        agent(name: "worker")
        |> model(create_openai_model("sample"))
        |> compact(create_result_compaction(-1, 0))

      // Act
      let actual = validate_agent(worker)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid compaction token threshold",
          AgentError(None, None, ConfigInvalid(InvalidTokenThreshold(-1))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject negative thresholds when validating a registered agent",
      )
    }),
    it("reject a negative protected suffix before measuring", fn() {
      // Act
      let actual = validate_compactions([create_result_compaction(4, -1)])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid protected result count",
          AgentError(None, None, ConfigInvalid(InvalidRecentCount(-1))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject a negative protected suffix before measuring",
      )
    }),
    it("refuse a negative tokenizer result", fn() {
      // Act
      let actual =
        apply_compactions(
          view(),
          [create_result_compaction(4, 0)],
          count_tokens: invalid,
        )

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid token measurement",
          AgentError(None, None, ConfigInvalid(InvalidTokenMeasurement(-1))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to refuse a negative tokenizer result",
      )
    }),
  ])
}

fn source(name: String) -> Source {
  Source(
    "org",
    SessionId(v5(nil, "session")),
    RunId(v5(nil, "run")),
    1,
    v5(nil, name),
  )
}

fn item(name: String, value: item) -> Sourced(item) {
  Sourced(Original(source(name)), value)
}

fn first() -> Sourced(ReplyPart) {
  item(
    "call",
    Exchange("one", "lookup", object([]), item("evidence", OutcomeUnknown), [
      item("body", ResultImage("image/png", <<1>>)),
      item("text", ResultText("old")),
    ]),
  )
}

fn view() -> History {
  let entries = [
    Input(Original(source("input")), [item("question", UserText("check"))]),
    Reply(Original(source("reply")), [
      item("intro", Text("looking")),
      first(),
      item(
        "peer",
        Exchange("two", "keep", object([]), item("second", Succeeded), [
          item("other", ResultText("detail")),
        ]),
      ),
    ]),
    Reply(Original(source("last")), [
      item(
        "again",
        Exchange("one", "lookup", object([]), item("new", Succeeded), [
          item("recent", ResultText("latest")),
        ]),
      ),
      item(
        "empty",
        Exchange("three", "empty", object([]), item("third", Succeeded), []),
      ),
    ]),
  ]
  let visible =
    from_list([
      source("input"),
      source("question"),
      source("reply"),
      source("intro"),
      source("call"),
      source("evidence"),
      source("body"),
      source("text"),
      source("peer"),
      source("second"),
      source("other"),
      source("last"),
      source("again"),
      source("new"),
      source("recent"),
      source("empty"),
      source("third"),
    ])
  let actor = Actor(ForPerson(Principal("reader", "org", ["authorized"])), [])
  let policy = rules() |> allow(role("authorized"), to: permission(Read))
  let audience = authorize_audience(policy, Read, by: actor, readers: [])
  let assert Ok(history) =
    load_history(Selection(entries, visible), read_selection, for: audience)
  history
}

fn read_selection(
  selection: Selection,
  _access: AudienceAccess,
) -> Result(Selection, Error(AgentError)) {
  Ok(selection)
}

fn large(_messages: List(Message)) -> Result(Int, Error(AgentError)) {
  Ok(8)
}

fn invalid(_messages: List(Message)) -> Result(Int, Error(AgentError)) {
  Ok(-1)
}

fn failed(_messages: List(Message)) -> Result(Int, Error(AgentError)) {
  Error(NotFound("Counter unavailable", AgentError(None, None, RunNotFound)))
}

fn measure(messages: List(Message)) -> Result(Int, Error(AgentError)) {
  case messages {
    [_, _, ToolResultMessage([ToolResult(_, _, [ResultText(_)], _), ..]), ..] ->
      Ok(4)
    _ -> Ok(8)
  }
}

fn growing(messages: List(Message)) -> Result(Int, Error(AgentError)) {
  case measure(messages) {
    Ok(4) -> Ok(9)
    other -> other
  }
}

fn recount(messages: List(Message)) -> Result(Int, Error(AgentError)) {
  case measure(messages) {
    Ok(4) -> failed(messages)
    other -> other
  }
}

fn marker() {
  [ResultText("Tool result cleared from model context.")]
}
