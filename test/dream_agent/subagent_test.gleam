//// Exercise helper storage and typed recovery without a running supervisor.

import checked_capacity.{capacity, depth}
import dream_access.{
  type Principal, Actor, ForPerson, Principal, create_agent_ref,
}
import dream_agent/action.{ActionRef, ActionRevision, AttemptId}
import dream_agent/agent.{type AgentBinding, agent, create_binding, model}
import dream_agent/config.{
  type Definition, type StoredInput, Pin, StoredInput, add_agent,
  add_historical_agent, add_provider, create_config, validate_config,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{
  type ForkWrite, FinishedStep, ForkStore, ForkWrite, PerSourceOrder, ReaderId,
  Run, RunAudience, SharedOrder,
}
import dream_agent/goal.{Assessment, NotAssessed}
import dream_agent/identity.{
  type RunId, type SessionId, DefinitionVersion, RunId, RunVersion, SessionId,
}
import dream_agent/limit.{
  AgentLimit, CountExecuting, HelperBudget, RequestCap, ResolvedControls, Shape,
  create_budget, get_agent_capacity,
}
import dream_agent/outcome.{
  type Driver, type Reason, Automatic, Cancelled, Completed,
  DefinitionUnavailable, Finished, HistoryDenied, InvalidHelperId, LimitReached,
  Manual, OutputPending, OwnershipLost, Ready, RunChanged, RunFinished,
  RunNotFound, Running, TextOutput, UnknownAgent, UserMessageStep, Waiting,
  WaitingForAgent,
}
import dream_agent/provider.{Model, ModelOptions}
import dream_agent/subagent.{
  type BackgroundStore, type Child, type ForkAdapter, type HelperAddress,
  type HelperMessage, type HelperSelector, type HelperStore, type MessageStore,
  type Parent, type Parking, type ReportReceipt, type TreeClaim, BackgroundStore,
  Child, Delivery, ForkAdapter, ForkSource, HelperAddress, HelperId,
  HelperMessage, HelperStore, KeepRunning, MessageReceipt, MessageStore,
  NamedHelper, Parent, Parked, ReportReceipt, ReportTrigger, TreeClaim,
  get_child, start_helper,
}
import dream_agent/tool.{
  type ToolCall, Rejected, Returned, ToolCall, ToolFailure, run_tool,
  text_output,
}
import dream_errors.{type Error}
import dream_uuid.{
  WrongLength, max, namespace_dns, namespace_oid, namespace_url, nil, to_string,
}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/option.{type Option, None, Some}
import gleam/result.{map}
import snippets/adapter.{adapter}
import snippets/background_reports.{park_if_idle, take_report}
import snippets/branch_tool.{branch_tool}
import snippets/helper_journal.{ask_helper, deliver, recover}
import snippets/message_tool.{message_tool}
import snippets/registered.{text_definition}

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}

type MessageTrace {
  Selected(HelperSelector)
  Checked(HelperMessage)
  Saved(HelperMessage)
  Reported(Error(AgentError))
}

type BranchTrace {
  Linked(ForkWrite)
  Ran(Child, ToolCall, String)
  Denied(Error(AgentError))
}

pub fn tests() -> TestSuite {
  describe("Helper journals", [
    it(
      "link the permitted prefix and execute only in the separate session",
      fn() {
        // Arrange
        let store =
          branch_store(SessionId(max), branch_child(), branch_editor())
        // Act
        let result =
          run_tool(
            branch_tool(),
            message_call(),
            store,
            arguments: "{\"task\":\"explore\"}",
          )
        let actual = #(
          result,
          receive_forever(store.transaction),
          receive_forever(store.transaction),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok(Returned(text_output("checked answer"))),
          Linked(ForkWrite(parent().run.session_id, 7, branch_editor(), None)),
          Ran(branch_child(), message_call(), "explore"),
        ))
        |> or_fail_with(
          "Expected the original session and cut to be linked and the new run to receive the task",
        )
      },
    ),
    it("withhold a branch when the authorized source becomes unavailable", fn() {
      // Arrange
      let original =
        branch_store(SessionId(max), branch_child(), branch_editor())
      let reason = problem(parent().run.id, HistoryDenied("unavailable"))
      let store =
        ForkAdapter(..original, authorize: fn(log, _, _) {
          Ok(ForkSource(
            branch_editor(),
            7,
            ForkStore(log, fn(_, _, _, _) { Error(reason) }, fn(_, _) {
              panic as "write after denial"
            }),
          ))
        })
      // Act
      let result =
        run_tool(
          branch_tool(),
          message_call(),
          store,
          arguments: "{\"task\":\"explore\"}",
        )
      let actual = #(result, receive_forever(store.transaction))
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to branch"))),
        Denied(reason),
      ))
      |> or_fail_with("Expected an inaccessible source to prevent the write")
    }),
    it("reject an editor from a different organization before reading", fn() {
      // Arrange
      let store =
        branch_store(
          SessionId(max),
          branch_child(),
          Principal("lee", "elsewhere", []),
        )
      // Act
      let result =
        run_tool(
          branch_tool(),
          message_call(),
          store,
          arguments: "{\"task\":\"explore\"}",
        )
      let actual = #(result, receive_forever(store.transaction))
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to branch"))),
        Denied(problem(parent().run.id, RunChanged)),
      ))
      |> or_fail_with("Expected a foreign editor to fail")
    }),
    it(
      "reject a writer returning the source session before child admission",
      fn() {
        // Arrange
        let original =
          branch_store(parent().run.session_id, branch_child(), branch_editor())
        let store =
          ForkAdapter(..original, admit: fn(_, _, _, _) {
            panic as "source admission"
          })
        // Act
        let result =
          run_tool(
            branch_tool(),
            message_call(),
            store,
            arguments: "{\"task\":\"explore\"}",
          )
        let assert Linked(_) = receive_forever(store.transaction)
        let actual = #(result, receive_forever(store.transaction))
        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok(Rejected(ToolFailure("Unable to branch"))),
          Denied(problem(parent().run.id, RunChanged)),
        ))
        |> or_fail_with("Expected no admission in the source session")
      },
    ),
    it("reject a different child session before delivering the task", fn() {
      // Arrange
      let store =
        branch_store(SessionId(namespace_url), branch_child(), branch_editor())
      // Act
      let result =
        run_tool(
          branch_tool(),
          message_call(),
          store,
          arguments: "{\"task\":\"explore\"}",
        )
      let assert Linked(_) = receive_forever(store.transaction)
      let actual = #(result, receive_forever(store.transaction))
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to branch"))),
        Denied(problem(parent().run.id, RunChanged)),
      ))
      |> or_fail_with("Expected the exact new session before driving work")
    }),
    it("preserve an ancestry refusal before creating another branch", fn() {
      // Arrange
      let original =
        branch_store(SessionId(max), branch_child(), branch_editor())
      let reason =
        problem(parent().run.id, HistoryDenied("another fork not permitted"))
      let store =
        ForkAdapter(..original, authorize: fn(_, _, _) { Error(reason) })
      // Act
      let result =
        run_tool(
          branch_tool(),
          message_call(),
          store,
          arguments: "{\"task\":\"explore\"}",
        )
      let actual = #(result, receive_forever(store.transaction))
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to branch"))),
        Denied(reason),
      ))
      |> or_fail_with("Expected the ancestry check before source resolution")
    }),
    it("withhold branch work when admission changes session ordering", fn() {
      // Arrange
      let expected = branch_child()
      let changed =
        Child(..expected, run: Run(..expected.run, order: PerSourceOrder))
      let store = branch_store(SessionId(max), changed, branch_editor())
      // Act
      let result =
        run_tool(
          branch_tool(),
          message_call(),
          store,
          arguments: "{\"task\":\"explore\"}",
        )
      let assert Linked(_) = receive_forever(store.transaction)
      let actual = #(result, receive_forever(store.transaction))
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to branch"))),
        Denied(problem(parent().run.id, RunChanged)),
      ))
      |> or_fail_with(
        "Expected the fork to preserve the effective session order",
      )
    }),

    it(
      "resolve a name and check the full action before saving its message",
      fn() {
        // Arrange
        let store = message_store(child(), child())
        let expected =
          HelperMessage(message_call(), address(), child(), "new evidence")
        // Act
        let result =
          run_tool(
            message_tool(),
            message_call(),
            store,
            arguments: "{\"by\":\"name\",\"target\":\"research\",\"message\":\"new evidence\"}",
          )
        let actual = #(
          result,
          receive_forever(store.transaction),
          receive_forever(store.transaction),
          receive_forever(store.transaction),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok(Returned(text_output(to_string(namespace_oid)))),
          Selected(NamedHelper("research")),
          Checked(expected),
          Saved(expected),
        ))
        |> or_fail_with(
          "Expected the message tool to resolve a name and check the full action before saving its message",
        )
      },
    ),
    it(
      "address a finished helper by ID and return the new run on its session",
      fn() {
        // Arrange
        let next =
          Child(..child(), run: Run(..child().run, id: RunId(namespace_url)))
        let store = message_store(finished(), next)
        // Act
        let result =
          run_tool(
            message_tool(),
            message_call(),
            store,
            arguments: "{\"by\":\"id\",\"target\":\"6ba7b812-9dad-11d1-80b4-00c04fd430c8\",\"message\":\"new evidence\"}",
          )
        let actual = #(result, receive_forever(store.transaction))
        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok(Returned(text_output(to_string(namespace_url)))),
          Selected(HelperId(RunId(namespace_oid))),
        ))
        |> or_fail_with(
          "Expected the message tool to address a finished helper by ID and return the new run on its session",
        )
      },
    ),
    it("reject a malformed helper ID before lookup", fn() {
      // Arrange
      let store = message_store(child(), child())
      // Act
      let result =
        run_tool(
          message_tool(),
          message_call(),
          store,
          arguments: "{\"by\":\"id\",\"target\":\"bad\",\"message\":\"new evidence\"}",
        )
      let actual = #(result, receive_forever(store.transaction))
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to deliver"))),
        Reported(problem(parent().run.id, InvalidHelperId(WrongLength(3)))),
      ))
      |> or_fail_with(
        "Expected the message tool to reject a malformed helper ID before lookup",
      )
    }),
    it("report an unknown address without attempting delivery", fn() {
      // Arrange
      let store =
        MessageStore(..message_store(child(), child()), resolve: fn(_, _, _) {
          Ok(None)
        })
      // Act
      let result =
        run_tool(
          message_tool(),
          message_call(),
          store,
          arguments: "{\"by\":\"name\",\"target\":\"research\",\"message\":\"new evidence\"}",
        )
      let actual = #(result, receive_forever(store.transaction))
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to deliver"))),
        Reported(problem(parent().run.id, RunNotFound)),
      ))
      |> or_fail_with(
        "Expected the message tool to report an unknown address without attempting delivery",
      )
    }),
    it("refuse a stale caller from a different organization", fn() {
      // Arrange
      let store = message_store(child(), child())
      // Act
      let result =
        run_tool(
          message_tool(),
          ToolCall(
            ..message_call(),
            actor: Actor(ForPerson(Principal("lee", "other", [])), []),
          ),
          store,
          arguments: "{\"by\":\"name\",\"target\":\"research\",\"message\":\"new evidence\"}",
        )
      let actual = #(result, receive_forever(store.transaction))
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to deliver"))),
        Reported(problem(parent().run.id, RunChanged)),
      ))
      |> or_fail_with(
        "Expected the message tool to refuse a stale caller from a different organization",
      )
    }),
    it("refuse a caller from a different parent", fn() {
      // Arrange
      let store = message_store(child(), child())
      // Act
      let result =
        run_tool(
          message_tool(),
          ToolCall(..message_call(), run_id: RunId(nil)),
          store,
          arguments: "{\"by\":\"name\",\"target\":\"research\",\"message\":\"new evidence\"}",
        )
      let actual = #(result, receive_forever(store.transaction))
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to deliver"))),
        Reported(problem(RunId(nil), RunChanged)),
      ))
      |> or_fail_with(
        "Expected the message tool to refuse a caller from a different parent",
      )
    }),
    it("refuse an unrelated child with the same display name", fn() {
      // Arrange
      let unrelated = Child(..child(), parent: RunId(max))
      let store = message_store(unrelated, child())
      // Act
      let result =
        run_tool(
          message_tool(),
          message_call(),
          store,
          arguments: "{\"by\":\"name\",\"target\":\"research\",\"message\":\"new evidence\"}",
        )
      let actual = #(
        result,
        receive_forever(store.transaction),
        receive_forever(store.transaction),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to deliver"))),
        Selected(NamedHelper("research")),
        Reported(problem(parent().run.id, RunChanged)),
      ))
      |> or_fail_with(
        "Expected the message tool to refuse an unrelated child with the same display name",
      )
    }),
    it("refuse a destination in another organization", fn() {
      // Arrange
      let foreign =
        Child(..child(), run: Run(..child().run, organization: "other"))
      let store = message_store(foreign, foreign)
      // Act
      let result =
        run_tool(
          message_tool(),
          message_call(),
          store,
          arguments: "{\"by\":\"name\",\"target\":\"research\",\"message\":\"new evidence\"}",
        )
      let actual = #(
        result,
        receive_forever(store.transaction),
        receive_forever(store.transaction),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to deliver"))),
        Selected(NamedHelper("research")),
        Reported(problem(parent().run.id, RunChanged)),
      ))
      |> or_fail_with(
        "Expected the message tool to refuse a destination in another organization",
      )
    }),
    it("verify the resolved name before authorization", fn() {
      // Arrange
      let store = message_store(child(), child())
      // Act
      let result =
        run_tool(
          message_tool(),
          message_call(),
          store,
          arguments: "{\"by\":\"name\",\"target\":\"unrelated\",\"message\":\"new evidence\"}",
        )
      let actual = #(
        result,
        receive_forever(store.transaction),
        receive_forever(store.transaction),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to deliver"))),
        Selected(NamedHelper("unrelated")),
        Reported(problem(parent().run.id, RunChanged)),
      ))
      |> or_fail_with(
        "Expected the message tool to verify the resolved name before authorization",
      )
    }),
    it("check the proposed ID against the registered address", fn() {
      // Arrange
      let store = message_store(child(), child())
      // Act
      let result =
        run_tool(
          message_tool(),
          message_call(),
          store,
          arguments: "{\"by\":\"id\",\"target\":\"6ba7b811-9dad-11d1-80b4-00c04fd430c8\",\"message\":\"new evidence\"}",
        )
      let actual = #(
        result,
        receive_forever(store.transaction),
        receive_forever(store.transaction),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to deliver"))),
        Selected(HelperId(RunId(namespace_url))),
        Reported(problem(parent().run.id, RunChanged)),
      ))
      |> or_fail_with(
        "Expected the message tool to check the proposed ID against the registered address",
      )
    }),
    it("refuse another agent under a matching display name", fn() {
      // Arrange
      let substituted =
        Child(..child(), run: Run(..child().run, pin: parent().run.pin))
      let store = message_store(substituted, substituted)
      // Act
      let result =
        run_tool(
          message_tool(),
          message_call(),
          store,
          arguments: "{\"by\":\"name\",\"target\":\"research\",\"message\":\"new evidence\"}",
        )
      let actual = #(
        result,
        receive_forever(store.transaction),
        receive_forever(store.transaction),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to deliver"))),
        Selected(NamedHelper("research")),
        Reported(problem(parent().run.id, RunChanged)),
      ))
      |> or_fail_with(
        "Expected the message tool to refuse another agent under a matching display name",
      )
    }),
    it("refuse another session before authorization", fn() {
      // Arrange
      let wrong =
        Child(
          ..child(),
          run: Run(..child().run, session_id: SessionId(namespace_url)),
        )
      let store = message_store(wrong, wrong)
      // Act
      let result =
        run_tool(
          message_tool(),
          message_call(),
          store,
          arguments: "{\"by\":\"name\",\"target\":\"research\",\"message\":\"new evidence\"}",
        )
      let actual = #(
        result,
        receive_forever(store.transaction),
        receive_forever(store.transaction),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to deliver"))),
        Selected(NamedHelper("research")),
        Reported(problem(parent().run.id, RunChanged)),
      ))
      |> or_fail_with(
        "Expected the message tool to refuse another session before authorization",
      )
    }),
    it("keep a private denial out of the model response and skip storage", fn() {
      // Arrange
      let store =
        MessageStore(..message_store(child(), child()), authorize: fn(_, _, _) {
          Error(problem(parent().run.id, HistoryDenied("private")))
        })
      // Act
      let result =
        run_tool(
          message_tool(),
          message_call(),
          store,
          arguments: "{\"by\":\"name\",\"target\":\"research\",\"message\":\"new evidence\"}",
        )
      let actual = #(
        result,
        receive_forever(store.transaction),
        receive_forever(store.transaction),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to deliver"))),
        Selected(NamedHelper("research")),
        Reported(problem(parent().run.id, HistoryDenied("private"))),
      ))
      |> or_fail_with(
        "Expected the message tool to keep a private denial out of the model response and skip storage",
      )
    }),
    it("preserve the error when authority changes at commit", fn() {
      // Arrange
      let expected =
        HelperMessage(message_call(), address(), child(), "new evidence")
      let store =
        MessageStore(..message_store(child(), child()), save: fn(_, _, _) {
          Error(problem(parent().run.id, OwnershipLost))
        })
      // Act
      let result =
        run_tool(
          message_tool(),
          message_call(),
          store,
          arguments: "{\"by\":\"name\",\"target\":\"research\",\"message\":\"new evidence\"}",
        )
      let actual = #(
        result,
        receive_forever(store.transaction),
        receive_forever(store.transaction),
        receive_forever(store.transaction),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to deliver"))),
        Selected(NamedHelper("research")),
        Checked(expected),
        Reported(problem(parent().run.id, OwnershipLost)),
      ))
      |> or_fail_with(
        "Expected the message tool to preserve the error when authority changes at commit",
      )
    }),
    it("reject a receipt for a different action revision", fn() {
      // Arrange
      let expected =
        HelperMessage(message_call(), address(), child(), "new evidence")
      let store =
        MessageStore(
          ..message_store(child(), child()),
          save: fn(_, _, message: HelperMessage) {
            Ok(MessageReceipt(
              message.call.action_ref,
              ActionRevision(nil),
              address(),
              child(),
              1,
              2,
            ))
          },
        )
      // Act
      let result =
        run_tool(
          message_tool(),
          message_call(),
          store,
          arguments: "{\"by\":\"name\",\"target\":\"research\",\"message\":\"new evidence\"}",
        )
      let actual = #(
        result,
        receive_forever(store.transaction),
        receive_forever(store.transaction),
        receive_forever(store.transaction),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to deliver"))),
        Selected(NamedHelper("research")),
        Checked(expected),
        Reported(problem(parent().run.id, RunChanged)),
      ))
      |> or_fail_with(
        "Expected the message tool to reject a receipt for a different action revision",
      )
    }),
    it("reject an unexpected replacement of an active child", fn() {
      // Arrange
      let expected =
        HelperMessage(message_call(), address(), child(), "new evidence")
      let wrong =
        Child(..child(), run: Run(..child().run, id: RunId(namespace_url)))
      let store = message_store(child(), wrong)
      // Act
      let result =
        run_tool(
          message_tool(),
          message_call(),
          store,
          arguments: "{\"by\":\"name\",\"target\":\"research\",\"message\":\"new evidence\"}",
        )
      let actual = #(
        result,
        receive_forever(store.transaction),
        receive_forever(store.transaction),
        receive_forever(store.transaction),
        receive_forever(store.transaction),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to deliver"))),
        Selected(NamedHelper("research")),
        Checked(expected),
        Saved(expected),
        Reported(problem(parent().run.id, RunChanged)),
      ))
      |> or_fail_with(
        "Expected the message tool to reject an unexpected replacement of an active child",
      )
    }),
    it("reject a receipt that reuses the finished run", fn() {
      // Arrange
      let expected =
        HelperMessage(message_call(), address(), finished(), "new evidence")
      let store = message_store(finished(), finished())
      // Act
      let result =
        run_tool(
          message_tool(),
          message_call(),
          store,
          arguments: "{\"by\":\"name\",\"target\":\"research\",\"message\":\"new evidence\"}",
        )
      let actual = #(
        result,
        receive_forever(store.transaction),
        receive_forever(store.transaction),
        receive_forever(store.transaction),
        receive_forever(store.transaction),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to deliver"))),
        Selected(NamedHelper("research")),
        Checked(expected),
        Saved(expected),
        Reported(problem(parent().run.id, RunChanged)),
      ))
      |> or_fail_with(
        "Expected the message tool to reject a receipt that reuses the finished run",
      )
    }),
    it("verify session continuity on a new child receipt", fn() {
      // Arrange
      let expected =
        HelperMessage(message_call(), address(), finished(), "new evidence")
      let wrong =
        Child(
          ..child(),
          run: Run(
            ..child().run,
            id: RunId(namespace_url),
            session_id: SessionId(namespace_url),
          ),
        )
      let store = message_store(finished(), wrong)
      // Act
      let result =
        run_tool(
          message_tool(),
          message_call(),
          store,
          arguments: "{\"by\":\"name\",\"target\":\"research\",\"message\":\"new evidence\"}",
        )
      let actual = #(
        result,
        receive_forever(store.transaction),
        receive_forever(store.transaction),
        receive_forever(store.transaction),
        receive_forever(store.transaction),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Rejected(ToolFailure("Unable to deliver"))),
        Selected(NamedHelper("research")),
        Checked(expected),
        Saved(expected),
        Reported(problem(parent().run.id, RunChanged)),
      ))
      |> or_fail_with(
        "Expected the message tool to verify session continuity on a new child receipt",
      )
    }),

    it("reject a child that drops an inherited reader", fn() {
      // Arrange
      let incomplete =
        Run(..child().run, audience: RunAudience(ReaderId("studio", "lee"), []))
      let store = commands(Child(..child(), run: incomplete))

      // Act
      let actual =
        start_helper(
          parent(),
          store,
          agent: binding(),
          definition: definition(),
          input: "question",
        )
        |> map(get_child)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject a child that drops an inherited reader",
      )
    }),
    it("reject a report that loses a reader after delegation", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let incomplete =
        Run(
          ..finished().run,
          audience: RunAudience(ReaderId("studio", "lee"), []),
        )
      let store = commands(Child(..finished(), run: incomplete))

      // Act
      let actual = deliver(helper, store, fresh())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, RunChanged)))
      |> or_fail_with(
        "Expected the operation to reject a report that loses a reader after delegation",
      )
    }),
    it("leave a busy parent running if a report beat the wait", fn() {
      // Arrange
      let store = background(KeepRunning, None)

      // Act
      let actual = park_if_idle(parent(), store)

      // Assert
      actual
      |> should
      |> be_equal(Ok(parent()))
      |> or_fail_with(
        "Expected to leave a busy parent running if a report beat the wait",
      )
    }),
    it("keep the outstanding children in their spawn order", fn() {
      // Arrange
      let store =
        background(
          Parked(RunVersion(namespace_url), child().run.id, [
            RunId(namespace_url),
          ]),
          None,
        )

      // Act
      let actual = park_if_idle(parent(), store)

      // Assert
      actual
      |> should
      |> be_equal(Ok(parked(Automatic)))
      |> or_fail_with(
        "Expected to keep the outstanding children in their spawn order",
      )
    }),
    it("reject a parked parent without a new version", fn() {
      // Arrange
      let store =
        background(Parked(parent().run.version, child().run.id, []), None)

      // Act
      let actual = park_if_idle(parent(), store)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to reject a parked parent without a new version",
      )
    }),
    it("reject the tree root substituted for a pending child", fn() {
      // Arrange
      let store =
        background(
          Parked(RunVersion(max), child().run.id, [parent().claim.root]),
          None,
        )

      // Act
      let actual = park_if_idle(parent(), store)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to reject the tree root substituted for a pending child",
      )
    }),
    it("preserve a lost claim when parking", fn() {
      // Arrange
      let current = background(KeepRunning, None)
      let store =
        BackgroundStore(..current, park: fn(_, _) {
          Error(problem(parent().run.id, OwnershipLost))
        })

      // Act
      let actual = park_if_idle(parent(), store)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, OwnershipLost)))
      |> or_fail_with("Expected to preserve a lost claim when parking")
    }),
    it("resume an automatic parent with the original report identity", fn() {
      // Arrange
      let current = parked(Automatic)
      let store = background(KeepRunning, Some(receipt()))
      let expected =
        Parent(
          ..current,
          run: Run(..current.run, version: RunVersion(max), status: Running),
        )

      // Act
      let actual = take_report(current, store, ReportTrigger(namespace_oid))

      // Assert
      actual
      |> should
      |> be_equal(Ok(Some(Delivery(expected, child().run.id, 2))))
      |> or_fail_with(
        "Expected to resume an automatic parent with the original report identity",
      )
    }),
    it("make a manual report available without driving another step", fn() {
      // Arrange
      let current = parked(Manual)
      let store = background(KeepRunning, Some(receipt()))
      let expected =
        Parent(
          ..current,
          run: Run(..current.run, version: RunVersion(max), status: Ready),
        )

      // Act
      let actual = take_report(current, store, ReportTrigger(namespace_oid))

      // Assert
      actual
      |> should
      |> be_equal(Ok(Some(Delivery(expected, child().run.id, 2))))
      |> or_fail_with(
        "Expected to make a manual report available without driving another step",
      )
    }),
    it("deliver to a still running parent without changing the driver", fn() {
      // Arrange
      let current = parent()
      let store = background(KeepRunning, Some(receipt()))
      let expected =
        Parent(
          ..current,
          run: Run(..current.run, version: RunVersion(max), status: Running),
        )

      // Act
      let actual = take_report(current, store, ReportTrigger(namespace_oid))

      // Assert
      actual
      |> should
      |> be_equal(Ok(Some(Delivery(expected, child().run.id, 2))))
      |> or_fail_with(
        "Expected to deliver to a still running parent without changing the driver",
      )
    }),
    it("leave an already consumed wake-up alone", fn() {
      // Arrange
      let current = parked(Automatic)
      let store = background(KeepRunning, None)

      // Act
      let actual = take_report(current, store, ReportTrigger(namespace_oid))

      // Assert
      actual
      |> should
      |> be_equal(Ok(None))
      |> or_fail_with("Expected to leave an already consumed wake-up alone")
    }),
    it("propagate a lost claim when taking a report", fn() {
      // Arrange
      let current = parked(Automatic)
      let store = background(KeepRunning, Some(receipt()))

      // Act
      let actual = take_report(current, store, ReportTrigger(nil))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, OwnershipLost)))
      |> or_fail_with("Expected to propagate a lost claim when taking a report")
    }),
    it("reject a child claiming to be its own parent", fn() {
      // Arrange
      let current = parked(Automatic)
      let store =
        background(
          KeepRunning,
          Some(ReportReceipt(..receipt(), child: current.run.id)),
        )

      // Act
      let actual = take_report(current, store, ReportTrigger(namespace_oid))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to reject a child claiming to be its own parent",
      )
    }),
    it("reject a response reusing the parked version", fn() {
      // Arrange
      let current = parked(Automatic)
      let store =
        background(
          KeepRunning,
          Some(ReportReceipt(..receipt(), version: current.run.version)),
        )

      // Act
      let actual = take_report(current, store, ReportTrigger(namespace_oid))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to reject a response reusing the parked version",
      )
    }),
    it("preserve cancellation after a late report", fn() {
      // Arrange
      let end = Cancelled("lee", "done")
      let current =
        Parent(..parent(), run: Run(..parent().run, status: Finished(end)))
      let store = background(KeepRunning, Some(receipt()))

      // Act
      let actual = take_report(current, store, ReportTrigger(namespace_oid))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunFinished(end))))
      |> or_fail_with("Expected to preserve cancellation after a late report")
    }),
    it("start a bound helper with its own durable ID", fn() {
      // Arrange
      let store = commands(child())

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Ok(child().run.id))
      |> or_fail_with(
        "Expected to start a bound helper with its own durable ID",
      )
    }),
    it("preserve the accepted journal and inherited budgets", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )

      // Act
      let actual = get_child(helper)

      // Assert
      actual
      |> should
      |> be_equal(child())
      |> or_fail_with(
        "Expected to preserve the accepted journal and inherited budgets",
      )
    }),
    it("refuse a finished parent before calling the writer", fn() {
      // Arrange
      let end = Cancelled("lee", "done")
      let source =
        Parent(..parent(), run: Run(..parent().run, status: Finished(end)))

      // Act
      let actual =
        ask_helper(
          source,
          commands(child()),
          binding(),
          definition(),
          "question",
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunFinished(end))))
      |> or_fail_with(
        "Expected to refuse a finished parent before calling the writer",
      )
    }),
    it("require a parked parent to resume before spawning", fn() {
      // Arrange
      let source =
        Parent(..parent(), run: Run(..parent().run, status: Waiting([])))

      // Act
      let actual =
        ask_helper(
          source,
          commands(child()),
          binding(),
          definition(),
          "question",
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to require a parked parent to resume before spawning",
      )
    }),
    it("return a lost claim without accepting a helper", fn() {
      // Arrange
      let source = Parent(..parent(), claim: fresh())

      // Act
      let actual =
        ask_helper(
          source,
          commands(child()),
          binding(),
          definition(),
          "question",
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, OwnershipLost)))
      |> or_fail_with(
        "Expected to return a lost claim without accepting a helper",
      )
    }),
    it("propagate the tree limit from the locked writer", fn() {
      // Arrange
      let current = commands(child())
      let store =
        HelperStore(..current, start: fn(_, source: Parent, _) {
          Error(problem(
            source.run.id,
            LimitReached(
              AgentLimit(get_agent_capacity(
                source.controls.shape.concurrent_agents,
              )),
            ),
          ))
        })

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, LimitReached(AgentLimit(20)))))
      |> or_fail_with(
        "Expected to propagate the tree limit from the locked writer",
      )
    }),
    it("reject an unregistered helper before storage", fn() {
      // Arrange
      let other: AgentBinding(String, String, String) =
        agent(name: "other") |> create_binding(reference: create_agent_ref(nil))

      // Act
      let actual =
        ask_helper(parent(), commands(child()), other, definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(unbound(UnknownAgent(create_agent_ref(nil)))))
      |> or_fail_with(
        "Expected to reject an unregistered helper before storage",
      )
    }),
    it("reject a definition other than the active one at admission", fn() {
      // Arrange
      let old = text_definition(DefinitionVersion("old"))

      // Act
      let actual =
        ask_helper(parent(), commands(child()), binding(), old, "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(unbound(DefinitionUnavailable)))
      |> or_fail_with(
        "Expected to reject a definition other than the active one at admission",
      )
    }),
    it("reject a different immediate parent on admission", fn() {
      // Arrange
      let item = child()
      let store = commands(Child(..item, parent: RunId(max)))

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to reject a different immediate parent on admission",
      )
    }),
    it("reject a different tree on admission", fn() {
      // Arrange
      let item = child()
      let store = commands(Child(..item, root: RunId(nil)))

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with("Expected to reject a different tree on admission")
    }),
    it("reject the parent ID reused as a child on admission", fn() {
      // Arrange
      let item = child()
      let store = commands(Child(..item, run: Run(..item.run, id: item.parent)))

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to reject the parent ID reused as a child on admission",
      )
    }),
    it("reject the lead ID reused as a child on admission", fn() {
      // Arrange
      let item = child()
      let store = commands(Child(..item, run: Run(..item.run, id: item.root)))

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to reject the lead ID reused as a child on admission",
      )
    }),
    it("reject a reused parent session on admission", fn() {
      // Arrange
      let item = child()
      let store =
        commands(
          Child(
            ..item,
            run: Run(..item.run, session_id: parent().run.session_id),
          ),
        )

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with("Expected to reject a reused parent session on admission")
    }),
    it("reject a different organization on admission", fn() {
      // Arrange
      let item = child()
      let store =
        commands(Child(..item, run: Run(..item.run, organization: "elsewhere")))

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to reject a different organization on admission",
      )
    }),
    it("reject a different driver on admission", fn() {
      // Arrange
      let item = child()
      let store = commands(Child(..item, run: Run(..item.run, driver: Manual)))

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with("Expected to reject a different driver on admission")
    }),
    it("reject a substituted registration on admission", fn() {
      // Arrange
      let item = child()
      let store =
        commands(Child(..item, run: Run(..item.run, pin: parent().run.pin)))

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to reject a substituted registration on admission",
      )
    }),
    it("reject a dropped budget on admission", fn() {
      // Arrange
      let item = child()
      let store =
        commands(
          Child(
            ..item,
            controls: ResolvedControls(..item.controls, inherited: []),
          ),
        )

      // Act
      let actual =
        ask_helper(parent(), store, binding(), definition(), "question")

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(parent().run.id, RunChanged)))
      |> or_fail_with("Expected to reject a dropped budget on admission")
    }),
    it("return the final output once the new owner records the report", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let store = commands(finished())

      // Act
      let actual = deliver(helper, store, fresh())

      // Assert
      actual
      |> should
      |> be_equal(Ok("answer"))
      |> or_fail_with(
        "Expected to return the final output once the new owner records the report",
      )
    }),
    it("recover a committed child after takeover and deliver its report", fn() {
      // Arrange
      let store = commands(finished())
      let source = Parent(..parent(), claim: fresh())
      let assert Ok(helper) =
        recover(child().run.id, store, source, binding(), definition())

      // Act
      let actual = deliver(helper, store, fresh())

      // Assert
      actual
      |> should
      |> be_equal(Ok("answer"))
      |> or_fail_with(
        "Expected to recover a committed child after takeover and deliver its report",
      )
    }),
    it(
      "deliver the original version after a newer definition is registered",
      fn() {
        // Arrange
        let old = commands(finished())
        let assert Ok(registry) =
          create_config()
          |> add_provider(adapter())
          |> add_agent(
            binding(),
            definition: text_definition(DefinitionVersion("updated")),
          )
          |> add_historical_agent(binding(), definition: definition())
          |> validate_config
        let store = HelperStore(..old, registry:)
        let assert Ok(helper) =
          recover(child().run.id, store, parent(), binding(), definition())

        // Act
        let actual = deliver(helper, store, fresh())

        // Assert
        actual
        |> should
        |> be_equal(Ok("answer"))
        |> or_fail_with(
          "Expected to deliver the original version after a newer definition is registered",
        )
      },
    ),
    it("reject recovery for a child outside the current audience", fn() {
      // Arrange
      let store = commands(finished())

      // Act
      let actual = recover(RunId(nil), store, parent(), binding(), definition())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(RunId(nil), HistoryDenied("unavailable"))))
      |> or_fail_with(
        "Expected to reject recovery for a child outside the current audience",
      )
    }),
    it("check the recovered identity against the requested ID", fn() {
      // Arrange
      let item = finished()
      let store = commands(Child(..item, run: Run(..item.run, id: RunId(nil))))

      // Act
      let actual =
        recover(child().run.id, store, parent(), binding(), definition())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to check the recovered identity against the requested ID",
      )
    }),
    it("keep the report private when the commit loses ownership", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let store = commands(finished())

      // Act
      let actual = deliver(helper, store, parent().claim)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, OwnershipLost)))
      |> or_fail_with(
        "Expected to keep the report private when the commit loses ownership",
      )
    }),
    it("refuse a report with an unrelated claim", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let store = commands(finished())

      // Act
      let actual =
        deliver(helper, store, TreeClaim(..fresh(), root: RunId(nil)))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, RunChanged)))
      |> or_fail_with("Expected to refuse a report with an unrelated claim")
    }),
    it("leave an unfinished child pending", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let store = commands(child())

      // Act
      let actual = deliver(helper, store, fresh())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, OutputPending)))
      |> or_fail_with("Expected to leave an unfinished child pending")
    }),
    it("preserve cancellation without reporting a success", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let end = Cancelled("lee", "done")
      let item = child()
      let store =
        commands(Child(..item, run: Run(..item.run, status: Finished(end))))

      // Act
      let actual = deliver(helper, store, fresh())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, RunFinished(end))))
      |> or_fail_with(
        "Expected to preserve cancellation without reporting a success",
      )
    }),
    it("refuse a report with a different session order", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let item = finished()
      let store =
        commands(Child(..item, run: Run(..item.run, order: SharedOrder)))

      // Act
      let actual = deliver(helper, store, fresh())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, RunChanged)))
      |> or_fail_with(
        "Expected to refuse a report with a different session order",
      )
    }),
    it("refuse a report with a different parent", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let item = finished()
      let store = commands(Child(..item, parent: RunId(max)))

      // Act
      let actual = deliver(helper, store, fresh())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, RunChanged)))
      |> or_fail_with("Expected to refuse a report with a different parent")
    }),
    it("refuse a report with a different definition", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let item = finished()
      let store =
        commands(Child(..item, run: Run(..item.run, pin: parent().run.pin)))

      // Act
      let actual = deliver(helper, store, fresh())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, RunChanged)))
      |> or_fail_with("Expected to refuse a report with a different definition")
    }),
    it("refuse a report with a lost budget", fn() {
      // Arrange
      let assert Ok(helper) =
        start_helper(
          parent(),
          commands(child()),
          agent: binding(),
          definition: definition(),
          input: "question",
        )
      let item = finished()
      let store =
        commands(
          Child(
            ..item,
            controls: ResolvedControls(..item.controls, inherited: []),
          ),
        )

      // Act
      let actual = deliver(helper, store, fresh())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(child().run.id, RunChanged)))
      |> or_fail_with("Expected to refuse a report with a lost budget")
    }),
  ])
}

fn binding() -> AgentBinding(String, String, String) {
  agent(name: "researcher")
  |> model(Model("example", "local", ModelOptions([])))
  |> create_binding(reference: create_agent_ref(namespace_url))
}

fn definition() -> Definition(String, String) {
  text_definition(DefinitionVersion("research"))
}

fn parent() -> Parent {
  let run =
    Run(
      RunId(namespace_dns),
      RunVersion(nil),
      Automatic,
      SessionId(nil),
      SharedOrder,
      Pin(create_agent_ref(nil), DefinitionVersion("writer")),
      "studio",
      Running,
      None,
      Assessment(NotAssessed, [], []),
      [],
      RunAudience(ReaderId("studio", "lee"), [ReaderId("studio", "sam")]),
    )
  let controls =
    ResolvedControls(
      Shape(depth(3), capacity(20), 10, CountExecuting),
      create_budget(RequestCap(4)),
      [HelperBudget(max, create_budget(RequestCap(3)))],
    )
  Parent(run, TreeClaim(RunId(max), nil, 1), controls)
}

fn fresh() -> TreeClaim {
  TreeClaim(RunId(max), namespace_oid, 2)
}

fn child() -> Child {
  let source = parent()
  let run =
    Run(
      ..source.run,
      id: RunId(namespace_oid),
      version: RunVersion(namespace_dns),
      session_id: SessionId(max),
      order: PerSourceOrder,
      pin: Pin(create_agent_ref(namespace_url), DefinitionVersion("research")),
    )
  Child(source.run.id, source.claim.root, run, source.controls)
}

fn finished() -> Child {
  let saved = child()
  Child(
    ..saved,
    run: Run(
      ..saved.run,
      version: RunVersion(max),
      status: Finished(Completed(TextOutput("answer"))),
    ),
  )
}

fn problem(id: RunId, reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(Some(id), None, reason))
}

fn unbound(reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, reason))
}

fn commands(snapshot: Child) -> HelperStore(Child, String) {
  let assert Ok(registry) =
    create_config()
    |> add_provider(adapter())
    |> add_agent(binding(), definition: definition())
    |> validate_config
  HelperStore(snapshot, registry, accept, read, record)
}

fn accept(
  snapshot: Child,
  source: Parent,
  request: StoredInput,
) -> Result(Child, Error(AgentError)) {
  let expected = StoredInput(child().run.pin, "\"question\"")
  case source == parent(), request == expected {
    True, True -> Ok(snapshot)
    _, _ -> Error(problem(source.run.id, OwnershipLost))
  }
}

fn read(snapshot: Child, id: RunId) -> Result(Child, Error(AgentError)) {
  case id == child().run.id {
    True -> Ok(snapshot)
    False -> Error(problem(id, HistoryDenied("unavailable")))
  }
}

fn record(
  snapshot: Child,
  claim: TreeClaim,
  value: Child,
) -> Result(Nil, Error(AgentError)) {
  case claim == fresh(), snapshot == value, value == finished() {
    True, True, True -> Ok(Nil)
    _, _, _ -> Error(problem(value.run.id, OwnershipLost))
  }
}

fn parked(driver: Driver) -> Parent {
  let waiting =
    Waiting([
      WaitingForAgent(child().run.id),
      WaitingForAgent(RunId(namespace_url)),
    ])
  Parent(
    ..parent(),
    run: Run(
      ..parent().run,
      driver:,
      version: RunVersion(namespace_url),
      status: waiting,
    ),
  )
}

fn receipt() -> ReportReceipt {
  ReportReceipt(child().run.id, 2, RunVersion(max))
}

fn background(
  parking: Parking,
  report: Option(ReportReceipt),
) -> BackgroundStore(#(Parking, Option(ReportReceipt))) {
  BackgroundStore(
    store: #(parking, report),
    park: fn(pair, _) { Ok(pair.0) },
    consume: fn(pair, _, trigger) {
      case trigger == ReportTrigger(namespace_oid) {
        True -> Ok(pair.1)
        False -> Error(problem(parent().run.id, OwnershipLost))
      }
    },
  )
}

fn address() -> HelperAddress {
  HelperAddress(
    "research",
    child().run.id,
    child().run.session_id,
    child().run.pin,
  )
}

fn message_call() -> ToolCall {
  let actor =
    Actor(ForPerson(Principal("lee", "studio", [])), [parent().run.pin.agent])
  ToolCall(
    parent().run.id,
    "provider call",
    ActionRef(namespace_url),
    ActionRevision(max),
    AttemptId(nil),
    actor,
    None,
    "lead",
  )
}

fn message_store(
  selected: Child,
  receiver: Child,
) -> MessageStore(Subject(MessageTrace)) {
  let trace = new_subject()
  MessageStore(
    trace,
    parent(),
    fn(log, _, selector) {
      send(log, Selected(selector))
      Ok(Some(#(address(), selected)))
    },
    fn(log, _, message) {
      send(log, Checked(message))
      Ok(Nil)
    },
    fn(log, _, message) {
      send(log, Saved(message))
      Ok(MessageReceipt(
        message.call.action_ref,
        message.call.revision,
        message.address,
        receiver,
        1,
        2,
      ))
    },
    fn(reason) {
      send(trace, Reported(reason))
      ToolFailure("Unable to deliver")
    },
  )
}

fn branch_child() -> Child {
  let original = parent().run
  let separate =
    Run(..original, id: RunId(namespace_oid), session_id: SessionId(max))
  Child(original.id, parent().claim.root, separate, parent().controls)
}

fn branch_store(
  saved: SessionId,
  admitted: Child,
  person: Principal,
) -> ForkAdapter(Subject(BranchTrace), Subject(BranchTrace)) {
  let trace = new_subject()
  ForkAdapter(
    trace,
    parent(),
    fn(log, owner, call) {
      let assert True = owner.run.id == call.run_id
      Ok(ForkSource(
        person,
        7,
        ForkStore(
          log,
          fn(_, session, sequence, editor) {
            let assert True =
              #(session, sequence, editor) == #(owner.run.session_id, 7, person)
            Ok(FinishedStep(UserMessageStep))
          },
          fn(journal, write) {
            send(journal, Linked(write))
            Ok(saved)
          },
        ),
      ))
    },
    fn(_, _, _, session) {
      let assert True = session == saved
      Ok(admitted)
    },
    fn(log, _, separate, call, task) {
      send(log, Ran(separate, call, task))
      Ok("checked answer")
    },
    fn(reason) {
      send(trace, Denied(reason))
      ToolFailure("Unable to branch")
    },
  )
}

fn branch_editor() -> Principal {
  Principal("lee", "studio", [])
}
