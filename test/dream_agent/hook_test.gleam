//// Exercise each lifecycle callback through its public adapter.

import dream_agent/access.{create_tool_ref}
import dream_agent/anthropic_test.{request}
import dream_agent/hook.{
  Checked, CompactKeeping, DenyCall, HookCrashed, HookDeadline, HookTaskFailed,
  HookTimedOut, KeepResponse, KeepResult, Refused, ReplaceResult, RewriteCall,
  SendChanged, SendRequest, StopResponse, StopRun, ToolRequest, run_hook_task,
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
import gleam/erlang/process.{
  is_alive, new_subject, receive_forever, self, send, spawn_unlinked, trap_exits,
}
import gleam/json.{string}
import gleam/option.{None}
import snippets/after_model.{check_after_model}
import snippets/after_tool.{check_after_tool}
import snippets/before_compaction.{check_before_compaction}
import snippets/before_model.{check_before_model}
import snippets/before_tool.{check_before_tool}
import snippets/hook_deadline.{expire_check, timed_tool_check}

pub fn tests() -> TestSuite {
  describe("Lifecycle checks", [
    it("withhold a timed rewrite when timer registration fails", fn() {
      // Arrange
      let deadline = HookDeadline(fn(_) { Error(Nil) }, fn() { False })
      // Act
      let actual = timed_tool_check(proposal(), never_check, Nil, deadline)
      // Assert
      actual
      |> should
      |> be_equal(HookTaskFailed)
      |> or_fail_with("Expected a failed scheduler to withhold the proposal")
    }),
    it("skip a hook when its deadline already passed", fn() {
      // Arrange
      let deadline = HookDeadline(arm, fn() { True })
      // Act
      let actual = timed_tool_check(proposal(), never_check, Nil, deadline)
      // Assert
      actual
      |> should
      |> be_equal(HookTimedOut)
      |> or_fail_with("Expected expiry before calling the tool hook")
    }),
    it("preserve a timely refusal in a monitored check", fn() {
      // Arrange
      let deadline = HookDeadline(arm, fn() { False })
      // Act
      let actual =
        timed_tool_check(
          proposal(),
          fn(_, reason) { DenyCall(reason) },
          "restricted",
          deadline,
        )
      // Assert
      actual
      |> should
      |> be_equal(Refused("restricted"))
      |> or_fail_with("Expected timely refusal to remain binding")
    }),
    it(
      "discard a checked rewrite when the controlled clock advances during work",
      fn() {
        // Arrange
        let reads = new_subject()
        let done = new_subject()
        let deadline =
          HookDeadline(arm, fn() {
            let reply = new_subject()
            send(reads, reply)
            receive_forever(reply)
          })
        // Act
        let _owner =
          spawn_unlinked(fn() {
            send(
              done,
              timed_tool_check(
                proposal(),
                fn(_, _) { RewriteCall(string("changed")) },
                Nil,
                deadline,
              ),
            )
          })
        send(receive_forever(reads), False)
        send(receive_forever(reads), True)
        let actual = receive_forever(done)
        // Assert
        actual
        |> should
        |> be_equal(HookTimedOut)
        |> or_fail_with("Expected the late rewrite to be discarded")
      },
    ),
    it("terminate a blocked hook before returning expiry", fn() {
      // Arrange
      let tasks = new_subject()
      let running = new_subject()
      let done = new_subject()
      let deadline =
        HookDeadline(
          fn(task) {
            send(tasks, task)
            Ok(Nil)
          },
          fn() { False },
        )
      let _owner =
        spawn_unlinked(fn() {
          send(
            done,
            timed_tool_check(proposal(), block_hook, running, deadline),
          )
        })
      let task = receive_forever(tasks)
      let worker = receive_forever(running)
      // Act
      expire_check(task)
      let actual = #(receive_forever(done), is_alive(worker))
      // Assert
      actual
      |> should
      |> be_equal(#(HookTimedOut, False))
      |> or_fail_with("Expected expiry to stop the blocked worker")
    }),
    it("fail closed when the deadline clock crashes", fn() {
      // Arrange
      let deadline = HookDeadline(arm, fn() { panic as "clock unavailable" })
      // Act
      let actual = timed_tool_check(proposal(), never_check, Nil, deadline)
      // Assert
      actual
      |> should
      |> be_equal(HookTaskFailed)
      |> or_fail_with("Expected clock failure to prevent execution")
    }),
    it("keep a previous timer from stopping a later model check", fn() {
      // Arrange
      let tasks = new_subject()
      let first =
        HookDeadline(
          fn(task) {
            send(tasks, task)
            Ok(Nil)
          },
          fn() { False },
        )
      let assert Refused(_) =
        timed_tool_check(
          proposal(),
          fn(_, _) { DenyCall("denied") },
          Nil,
          first,
        )
      let old = receive_forever(tasks)
      let deadline = HookDeadline(arm, fn() { False })
      let subject = request([])
      // Act
      let actual =
        run_hook_task(
          subject,
          fn(input) {
            expire_check(old)
            check_before_model(input, fn(_, _) { SendRequest }, Nil)
          },
          deadline:,
        )
      // Assert
      actual
      |> should
      |> be_equal(Checked(subject))
      |> or_fail_with("Expected stale expiry to leave the model request intact")
    }),
    it("retain a failed tool outcome after a timely replacement", fn() {
      // Arrange
      let deadline = HookDeadline(arm, fn() { False })
      let subject = ToolResult("id", "lookup", [ResultText("private")], Failed)
      // Act
      let actual =
        run_hook_task(
          subject,
          fn(input) {
            check_after_tool(
              input,
              fn(_, _) { ReplaceResult([ResultText("filtered")]) },
              Nil,
            )
          },
          deadline:,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Checked(ToolResult("id", "lookup", [ResultText("filtered")], Failed)),
      )
      |> or_fail_with("Expected deadline handling to preserve failure evidence")
    }),
    it("keep the model response withheld after a policy crash", fn() {
      // Arrange
      let deadline = HookDeadline(arm, fn() { False })
      // Act
      let result =
        run_hook_task(
          response(),
          fn(input) {
            check_after_model(input, fn(_, _) { panic as "private" }, Nil)
          },
          deadline:,
        )
      let actual = has_crashed(result)
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with("Expected policy failure to stay private")
    }),
    it("carry checked context to a timely compaction", fn() {
      // Arrange
      let deadline = HookDeadline(arm, fn() { False })
      // Act
      let actual =
        run_hook_task(
          [],
          fn(input) {
            check_before_compaction(
              input,
              fn(_, item) { CompactKeeping(item) },
              "kept",
            )
          },
          deadline:,
        )
      // Assert
      actual
      |> should
      |> be_equal(Checked(CompactKeeping("kept")))
      |> or_fail_with("Expected checked compaction context")
    }),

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

fn arm(_task) {
  Ok(Nil)
}

fn proposal() {
  ToolRequest(create_tool_ref(nil), original_call(), string("input"))
}

fn never_check(_request, _services) {
  panic as "unexpected hook"
}

fn block_hook(_request, running) {
  trap_exits(True)
  send(running, self())
  receive_forever(new_subject())
}

fn has_crashed(result) -> Bool {
  case result {
    HookCrashed(_) -> True
    _ -> False
  }
}
