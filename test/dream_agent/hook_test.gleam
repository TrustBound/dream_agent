//// Exercise each lifecycle callback through its public adapter.

import dream_agent/access.{create_tool_ref}
import dream_agent/anthropic_test.{request}
import dream_agent/hook.{
  Checked, CompactKeeping, DenyCall, HookCrashed, KeepResponse, KeepResult,
  Refused, ReplaceResult, RewriteCall, SendChanged, SendRequest, StopResponse,
  StopRun, ToolRequest,
}
import dream_agent/message.{
  Failed, ResultText, ToolResult, UserMessage, UserText,
}
import dream_agent/provider.{
  type ModelResponse, EndOfTurn, ModelRequest, ModelResponse,
}
import dream_agent/tool_test.{original_call}
import dream_agent/usage.{Usage}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{nil}
import gleam/json.{string}
import gleam/option.{None}
import snippets/after_model.{check_after_model}
import snippets/after_tool.{check_after_tool}
import snippets/before_compaction.{check_before_compaction}
import snippets/before_model.{check_before_model}
import snippets/before_tool.{check_before_tool}

pub fn tests() -> TestSuite {
  describe("Lifecycle checks", [
    it("preserve refusal by a tool policy using its services", fn() {
      // Arrange
      let subject =
        ToolRequest(create_tool_ref(nil), original_call(), string("input"))
      // Act
      let actual =
        check_before_tool(
          subject,
          fn(proposal, denied) {
            let assert True = proposal.tool == denied
            DenyCall("restricted")
          },
          subject.tool,
        )
      // Assert
      actual
      |> should
      |> be_equal(Refused("restricted"))
      |> or_fail_with("Expected the proposed action to remain denied")
    }),
    it("return a proposal for revision without claiming authorization", fn() {
      // Arrange
      let subject =
        ToolRequest(create_tool_ref(nil), original_call(), string("input"))
      let replacement = string("changed")
      // Act
      let actual =
        check_before_tool(
          subject,
          fn(_, value) { RewriteCall(value) },
          replacement,
        )
      // Assert
      actual
      |> should
      |> be_equal(Checked(RewriteCall(replacement)))
      |> or_fail_with("Expected a rewrite to stay a proposal")
    }),
    it("scan result parts without changing a failed outcome", fn() {
      // Arrange
      let subject = ToolResult("id", "lookup", [ResultText("secret")], Failed)
      // Act
      let actual =
        check_after_tool(
          subject,
          fn(result, hidden) {
            let assert Failed = result.outcome
            ReplaceResult([ResultText(hidden)])
          },
          "filtered",
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Checked(ToolResult("id", "lookup", [ResultText("filtered")], Failed)),
      )
      |> or_fail_with(
        "Expected the new display parts to preserve failure and correlation",
      )
    }),
    it("preserve the original observation when a scanner accepts it", fn() {
      // Arrange
      let subject = ToolResult("id", "lookup", [], Failed)
      // Act
      let actual = check_after_tool(subject, fn(_, _) { KeepResult }, Nil)
      // Assert
      actual
      |> should
      |> be_equal(Checked(subject))
      |> or_fail_with("Expected an unchanged result")
    }),
    it("replace only messages in an outgoing request", fn() {
      // Arrange
      let subject = request([])
      let messages = [UserMessage([UserText("checked")])]
      // Act
      let actual =
        check_before_model(
          subject,
          fn(input, replacement) {
            let assert [] = input.messages
            SendChanged(replacement)
          },
          messages,
        )
      // Assert
      actual
      |> should
      |> be_equal(Checked(ModelRequest(..subject, messages:)))
      |> or_fail_with(
        "Expected the caller's model and settings to remain intact",
      )
    }),
    it("preserve approved model input and observed response", fn() {
      // Arrange
      let subject = request([])
      let reply = response()
      // Act
      let before = check_before_model(subject, fn(_, _) { SendRequest }, Nil)
      let after = check_after_model(reply, fn(_, _) { KeepResponse }, Nil)
      // Assert
      #(before, after)
      |> should
      |> be_equal(#(Checked(subject), Checked(reply)))
      |> or_fail_with("Expected the original request and response")
    }),
    it("refuse a send and withhold a recorded response independently", fn() {
      // Act
      let before =
        check_before_model(
          request([]),
          fn(_, reason) { StopRun(reason) },
          "input",
        )
      let after =
        check_after_model(
          response(),
          fn(reply, reason) { StopResponse(reply.message_id <> reason) },
          " blocked",
        )
      // Assert
      #(before, after)
      |> should
      |> be_equal(#(Refused("input"), Refused("reply blocked")))
      |> or_fail_with("Expected no deliverable value after either refusal")
    }),
    it("carry checked history into compaction advice", fn() {
      // Arrange
      let messages = [UserMessage([UserText("question")])]
      // Act
      let actual =
        check_before_compaction(
          messages,
          fn(history, keep) {
            let assert [UserMessage([UserText(text)])] = history
            CompactKeeping(keep <> text)
          },
          "keep ",
        )
      // Assert
      actual
      |> should
      |> be_equal(Checked(CompactKeeping("keep question")))
      |> or_fail_with("Expected the selected context to reach the compactor")
    }),
    it("withhold the value when a callback crashes", fn() {
      // Act
      let outcome =
        check_after_model(response(), fn(_, _) { panic as "private" }, Nil)
      let actual = case outcome {
        HookCrashed(_) -> True
        _ -> False
      }
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with("Expected a failed check to withhold the response")
    }),
  ])
}

fn response() -> ModelResponse {
  ModelResponse("reply", [], EndOfTurn, Usage(1, 1, 0, 0, 1, 0), None, None)
}
