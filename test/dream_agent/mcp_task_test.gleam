//// Exercise modern task discovery and polling across fresh transport processes.

import dream_access.{Actor, ForPerson, Principal}
import dream_agent/access.{ServerRef, create_tool_ref}
import dream_agent/action.{ActionRef, ActionRevision, AttemptId}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  ConnectionLost, InvalidEnvelope, InvalidPacket, InvalidPollInterval,
  ReusedRequest, TaskBindingChanged, TaskUnavailable, TaskUnsupported,
}
import dream_agent/identity.{IntegerId, RemoteTaskId, RunId}
import dream_agent/mcp.{
  type Pending, type ToolCall, Discovery, Matched, ToolCall, load_tool_revision,
}
import dream_agent/mcp_input.{
  type Exchange, InputBinding, InputKey, TaskCreated, ToolReply,
}
import dream_agent/mcp_task.{
  type Poll, type TaskSnapshot, AwaitInput, Cancelled, Completed, EvidenceOnly,
  Failed, Finished, InputRequired, InvalidDelay, Known, MalformedHint,
  ManualCheck, ManualPolling, NoHint, PollAt, Reconcile, Recorded,
  SuggestedDelay, TaskJournal, TaskKey, TaskSnapshot, UseCallerInterval, Working,
}
import dream_agent/outcome.{McpFailed}
import dream_agent/schema.{build_schema, field, string_schema}
import dream_agent/tool.{ToolCall as Invocation}
import dream_errors.{type Error, get_cause}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_oid, namespace_url, nil}
import gleam/dict.{from_list, new}
import gleam/dynamic/decode.{dict, dynamic, string, success}
import gleam/erlang/process.{
  demonitor_process, receive_forever, selector_receive_forever,
}
import gleam/json.{object, parse, string as text}
import gleam/option.{None, Some}
import gleam/string.{replace}
import gleam/time/duration.{milliseconds, nanoseconds, seconds}
import gleam/time/timestamp.{add, from_unix_seconds}
import snippets/mcp_discovery.{probe_server}
import snippets/mcp_post.{read_document}
import snippets/mcp_tasks.{
  check_state, record_handle, record_progress, recover_work,
}
import snippets/mcp_transport.{accept_document, close_transport, open_transport}
import snippets/open_input.{ask_peer}

pub fn tests() -> TestSuite {
  describe("Durable MCP tasks", [
    it(
      "retain the action through a changed provider call and a later task poll",
      fn() {
        // Arrange
        let first = binding()
        let next =
          Invocation(
            ..first.invocation,
            run_id: RunId(max),
            attempt: AttemptId(nil),
            call_id: "provider-retry",
          )
        let retry = InputBinding(..first, invocation: next)
        let saved = save_for(retry)
        let intent = first.invocation.action_ref
        // Act
        let actual = finish_on_fresh_connection(saved)
        // Assert
        actual
        |> should
        |> be_equal(#(
          intent,
          ActionRevision(namespace_url),
          AttemptId(nil),
          RunId(max),
          "provider-retry",
          IntegerId(8),
          IntegerId(9),
          RemoteTaskId("task/α"),
        ))
        |> or_fail_with(
          "Keep the intended action despite new run, provider, task and poll identities",
        )
      },
    ),
    it(
      "reject the first task for another intentional action with identical wire IDs",
      fn() {
        // Arrange
        let first = binding()
        let second =
          Invocation(
            ..first.invocation,
            action_ref: ActionRef(max),
            attempt: AttemptId(nil),
          )
        let key =
          InputKey(InputBinding(..first, invocation: second), IntegerId(8))
        let saved = save_for(first)
        // Act
        let actual = recover_work(key, journal(Some(Recorded(saved))))
        // Assert
        actual
        |> should
        |> be_equal(Error(cause(TaskBindingChanged)))
        |> or_fail_with("Never correlate intent by provider or RPC ID")
      },
    ),
    it("reject a stale handle when the approved details have changed", fn() {
      // Arrange
      let first = binding()
      let changed =
        Invocation(..first.invocation, revision: ActionRevision(max))
      let key =
        InputKey(InputBinding(..first, invocation: changed), IntegerId(8))
      let saved = save_for(first)
      // Act
      let actual = recover_work(key, journal(Some(Recorded(saved))))
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(TaskBindingChanged)))
      |> or_fail_with("Keep approved details with their original task")
    }),
    it("record the zero hint and preserve the effective deadline", fn() {
      // Arrange
      let seed = offer(",\"pollIntervalMs\":0")
      let at = from_unix_seconds(3)
      // Act
      let assert Ok(Recorded(saved)) =
        record_handle(
          seed,
          journal(None),
          UseCallerInterval(milliseconds(135)),
          at,
        )
      let actual = #(saved.record.hint, saved.next)
      // Assert
      actual
      |> should
      |> be_equal(#(InvalidDelay, PollAt(add(at, milliseconds(135)))))
      |> or_fail_with(
        "Preserve the zero hint diagnostic and the scheduled check",
      )
    }),
    it("record the negative hint and preserve the effective deadline", fn() {
      // Arrange
      let seed = offer(",\"pollIntervalMs\":-2")
      let at = from_unix_seconds(3)
      // Act
      let assert Ok(Recorded(saved)) =
        record_handle(
          seed,
          journal(None),
          UseCallerInterval(milliseconds(135)),
          at,
        )
      let actual = #(saved.record.hint, saved.next)
      // Assert
      actual
      |> should
      |> be_equal(#(InvalidDelay, PollAt(add(at, milliseconds(135)))))
      |> or_fail_with(
        "Preserve the negative hint diagnostic and the scheduled check",
      )
    }),
    it("record the fractional hint and preserve the effective deadline", fn() {
      // Arrange
      let seed = offer(",\"pollIntervalMs\":0.25")
      let at = from_unix_seconds(3)
      // Act
      let assert Ok(Recorded(saved)) =
        record_handle(
          seed,
          journal(None),
          UseCallerInterval(milliseconds(135)),
          at,
        )
      let actual = #(saved.record.hint, saved.next)
      // Assert
      actual
      |> should
      |> be_equal(#(InvalidDelay, PollAt(add(at, milliseconds(135)))))
      |> or_fail_with(
        "Preserve the fractional hint diagnostic and the scheduled check",
      )
    }),
    it(
      "record the integral decimal hint and preserve the effective deadline",
      fn() {
        // Arrange
        let seed = offer(",\"pollIntervalMs\":27.0")
        let at = from_unix_seconds(3)
        // Act
        let assert Ok(Recorded(saved)) =
          record_handle(
            seed,
            journal(None),
            UseCallerInterval(milliseconds(135)),
            at,
          )
        let actual = #(saved.record.hint, saved.next)
        // Assert
        actual
        |> should
        |> be_equal(#(SuggestedDelay(27), PollAt(add(at, milliseconds(27)))))
        |> or_fail_with(
          "Preserve the integral decimal hint diagnostic and the scheduled check",
        )
      },
    ),
    it("record the missing hint and preserve the effective deadline", fn() {
      // Arrange
      let seed = offer("")
      let at = from_unix_seconds(3)
      // Act
      let assert Ok(Recorded(saved)) =
        record_handle(
          seed,
          journal(None),
          UseCallerInterval(milliseconds(135)),
          at,
        )
      let actual = #(saved.record.hint, saved.next)
      // Assert
      actual
      |> should
      |> be_equal(#(NoHint, PollAt(add(at, milliseconds(135)))))
      |> or_fail_with(
        "Preserve the missing hint diagnostic and the scheduled check",
      )
    }),
    it("retain a malformed hint without scheduling a manual caller", fn() {
      // Arrange
      let seed = offer(",\"pollIntervalMs\":\"soon\"")
      // Act
      let assert Ok(Recorded(saved)) =
        record_handle(seed, journal(None), ManualPolling, from_unix_seconds(3))
      let assert MalformedHint(_) = saved.record.hint
      let actual = saved.next
      // Assert
      actual
      |> should
      |> be_equal(ManualCheck)
      |> or_fail_with("Keep the manual policy after a malformed hint")
    }),
    it("return to the caller interval when a later poll reports zero", fn() {
      // Arrange
      let assert Ok(Recorded(snapshot)) =
        record_handle(
          offer(",\"pollIntervalMs\":12"),
          journal(None),
          ManualPolling,
          from_unix_seconds(1),
        )
      let #(_, _, reply) =
        poll(snapshot, details("working", ",\"pollIntervalMs\":0"))
      let at = from_unix_seconds(2)
      // Act
      let assert Ok(Recorded(saved)) =
        record_progress(
          reply,
          journal(Some(Recorded(snapshot))),
          UseCallerInterval(milliseconds(81)),
          at,
        )
      let actual = #(saved.record.hint, saved.next)
      // Assert
      actual
      |> should
      |> be_equal(#(InvalidDelay, PollAt(add(at, milliseconds(81)))))
      |> or_fail_with("Discard the earlier interval and retain the bad hint")
    }),

    it(
      "reconcile a dispatched call when the connection closes before the task creation reply",
      fn() {
        // Arrange
        let #(revision, transport, wire) = connect("service", True, True)
        let original = binding()
        let assert Ok(exchange) = ask_peer(revision, tool(8), original)
        let #(id, document) = read_document(receive_forever(wire))
        let assert Ok(method) =
          parse(document, decode.field("method", string, success))
        close_transport(transport)
        // Act
        let actual = #(
          id,
          method,
          receive_result(exchange),
          recover_work(origin(), journal(None)),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          IntegerId(8),
          "tools/call",
          Error(cause(ConnectionLost)),
          Ok(Reconcile(
            ActionRef(namespace_oid),
            ActionRevision(namespace_url),
            AttemptId(max),
          )),
        ))
        |> or_fail_with(
          "Reconcile the dispatched attempt instead of issuing another call",
        )
      },
    ),
    it(
      "resume the same task after a lost status reply on the first connection",
      fn() {
        // Arrange
        let snapshot = stored()
        let store = journal(Some(Recorded(snapshot)))
        let #(revision, transport, wire) = connect("service", True, True)
        let assert Ok(pending) =
          check_state(origin(), revision, store, IntegerId(10))
        let #(id, document) = read_document(receive_forever(wire))
        let assert Ok(method) =
          parse(document, decode.field("method", string, success))
        close_transport(transport)
        let lost = receive_poll(pending)
        // Act
        let actual = #(id, method, lost, poll_request(snapshot))
        // Assert
        actual
        |> should
        |> be_equal(#(
          IntegerId(10),
          "tasks/get",
          Error(cause(ConnectionLost)),
          #(IntegerId(9), "tasks/get", "task/α"),
        ))
        |> or_fail_with("Read status again using the original task handle")
      },
    ),

    it("reject an invalid caller policy even on a terminal observation", fn() {
      // Arrange
      let snapshot = stored()
      let #(_, _, reply) = poll(snapshot, details("cancelled", ""))
      let store = journal(Some(Recorded(snapshot)))
      // Act
      let actual =
        record_progress(
          reply,
          store,
          UseCallerInterval(nanoseconds(-1)),
          from_unix_seconds(3),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InvalidPollInterval)))
      |> or_fail_with("Check an explicit delay before committing any state")
    }),
    it("keep a task parked if saving the new observation fails", fn() {
      // Arrange
      let snapshot = stored()
      let #(_, _, reply) = poll(snapshot, details("working", ""))
      let store =
        TaskJournal(..journal(Some(Recorded(snapshot))), save: fn(_, _) {
          Error(cause(TaskUnavailable))
        })
      // Act
      let actual =
        record_progress(reply, store, ManualPolling, from_unix_seconds(3))
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(TaskUnavailable)))
      |> or_fail_with("Never release an uncommitted result")
    }),

    it("preserve ordinary replies when both peers support tasks", fn() {
      // Arrange
      let document = "{\"resultType\":\"complete\",\"content\":[]}"
      let assert Ok(expected) = parse(document, dict(string, dynamic))
      // Act
      let actual = ask(document, True, True)
      // Assert
      actual
      |> should
      |> be_equal(Ok(ToolReply(expected)))
      |> or_fail_with(
        "Expected to preserve ordinary replies when both peers support tasks",
      )
    }),
    it(
      "reject an unsolicited task when the client omitted the capability",
      fn() {
        // Act
        let actual = ask(fields("working", ""), False, True)
        // Assert
        actual
        |> should
        |> be_equal(Error(cause(TaskUnsupported)))
        |> or_fail_with(
          "Expected to reject an unsolicited task when the client omitted the capability",
        )
      },
    ),
    it(
      "reject an unsolicited task when the server did not advertise tasks",
      fn() {
        // Act
        let actual = ask(fields("working", ""), True, False)
        // Assert
        actual
        |> should
        |> be_equal(Error(cause(TaskUnsupported)))
        |> or_fail_with(
          "Expected to reject an unsolicited task when the server did not advertise tasks",
        )
      },
    ),
    it(
      "return the original action for reconciliation after losing the creation reply",
      fn() {
        // Act
        let actual = recover_work(origin(), journal(None))
        // Assert
        actual
        |> should
        |> be_equal(
          Ok(Reconcile(
            ActionRef(namespace_oid),
            ActionRevision(namespace_url),
            AttemptId(max),
          )),
        )
        |> or_fail_with(
          "Expected to return the original action for reconciliation after losing the creation reply",
        )
      },
    ),
    it("refuse to poll when the creation response was lost", fn() {
      // Act
      let actual = before_send(None, "service", True, IntegerId(9))
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(TaskUnavailable)))
      |> or_fail_with(
        "Expected to refuse to poll when the creation response was lost",
      )
    }),
    it(
      "preserve the exact task ID and original invocation on a manual check",
      fn() {
        // Act
        let actual = stored().record.task
        // Assert
        actual
        |> should
        |> be_equal(TaskKey(origin(), "service", RemoteTaskId("task/α")))
        |> or_fail_with(
          "Expected to preserve the exact task ID and original invocation on a manual check",
        )
      },
    ),
    it("recover the absolute due time without moving it on takeover", fn() {
      // Arrange
      let at = from_unix_seconds(1)
      let assert Ok(Recorded(saved)) =
        record_handle(
          offer(",\"pollIntervalMs\":717"),
          journal(None),
          UseCallerInterval(seconds(2)),
          at,
        )
      // Act
      let actual = recover_work(origin(), journal(Some(Recorded(saved))))
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          Known(
            Recorded(TaskSnapshot(
              saved.record,
              PollAt(add(at, milliseconds(717))),
            )),
          ),
        ),
      )
      |> or_fail_with(
        "Expected to recover the absolute due time without moving it on takeover",
      )
    }),
    it("schedule a supplied positive fallback when no hint is returned", fn() {
      // Act
      let actual = next_step(offer(""), UseCallerInterval(milliseconds(175)))
      // Assert
      actual
      |> should
      |> be_equal(Ok(PollAt(add(from_unix_seconds(1), milliseconds(175)))))
      |> or_fail_with(
        "Expected to schedule a supplied positive fallback when no hint is returned",
      )
    }),
    it("keep the full precision of a positive nanosecond", fn() {
      // Act
      let actual = next_step(offer(""), UseCallerInterval(nanoseconds(1)))
      // Assert
      actual
      |> should
      |> be_equal(Ok(PollAt(add(from_unix_seconds(1), nanoseconds(1)))))
      |> or_fail_with(
        "Expected to keep the full precision of a positive nanosecond",
      )
    }),
    it("reject a negative nanosecond without rounding", fn() {
      // Act
      let actual = next_step(offer(""), UseCallerInterval(nanoseconds(-1)))
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InvalidPollInterval)))
      |> or_fail_with(
        "Expected to reject a negative nanosecond without rounding",
      )
    }),
    it("leave a missing interval to the harness when requested", fn() {
      // Act
      let actual = next_step(offer(""), ManualPolling)
      // Assert
      actual
      |> should
      |> be_equal(Ok(ManualCheck))
      |> or_fail_with(
        "Expected to leave a missing interval to the harness when requested",
      )
    }),
    it("refuse a zero caller delay even when the peer supplied a hint", fn() {
      // Act
      let actual =
        record_handle(
          offer(",\"pollIntervalMs\":90"),
          journal(None),
          UseCallerInterval(milliseconds(0)),
          from_unix_seconds(1),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InvalidPollInterval)))
      |> or_fail_with(
        "Expected to refuse a zero caller delay even when the peer supplied a hint",
      )
    }),
    it(
      "refuse a negative caller delay even when the peer supplied a hint",
      fn() {
        // Act
        let actual =
          record_handle(
            offer(",\"pollIntervalMs\":90"),
            journal(None),
            UseCallerInterval(milliseconds(-1)),
            from_unix_seconds(1),
          )
        // Assert
        actual
        |> should
        |> be_equal(Error(cause(InvalidPollInterval)))
        |> or_fail_with(
          "Expected to refuse a negative caller delay even when the peer supplied a hint",
        )
      },
    ),
    it("check even a terminal seed for its detailed result", fn() {
      // Arrange
      let assert Ok(TaskCreated(seed)) =
        ask(fields("completed", ""), True, True)
      // Act
      let actual = next_step(seed, ManualPolling)
      // Assert
      actual
      |> should
      |> be_equal(Ok(ManualCheck))
      |> or_fail_with(
        "Expected to check even a terminal seed for its detailed result",
      )
    }),
    it("refuse a seed with an unknown status", fn() {
      // Arrange
      let assert Ok(TaskCreated(seed)) = ask(fields("pending", ""), True, True)
      // Act
      let actual = next_step(seed, ManualPolling)
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InvalidEnvelope)))
      |> or_fail_with("Expected to refuse a seed with an unknown status")
    }),
    it("reject a malformed task before persistence", fn() {
      // Arrange
      let assert Ok(TaskCreated(seed)) =
        ask("{\"resultType\":\"task\"}", True, True)
      // Act
      let actual = classify(next_step(seed, ManualPolling))
      // Assert
      actual
      |> should
      |> be_equal("invalid")
      |> or_fail_with("Expected to reject a malformed task before persistence")
    }),
    it("reject an observation from a different originating request", fn() {
      // Act
      let actual =
        recover_work(
          InputKey(binding(), IntegerId(7)),
          journal(Some(Recorded(stored()))),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(TaskBindingChanged)))
      |> or_fail_with(
        "Expected to reject an observation from a different originating request",
      )
    }),
    it("require a fresh RPC ID on a new connection", fn() {
      // Act
      let actual =
        before_send(Some(Recorded(stored())), "service", True, IntegerId(8))
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(ReusedRequest(IntegerId(8)))))
      |> or_fail_with("Expected to require a fresh RPC ID on a new connection")
    }),
    it("reject another endpoint before sending", fn() {
      // Act
      let actual =
        before_send(Some(Recorded(stored())), "other", True, IntegerId(9))
      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            None,
            McpFailed("other", TaskBindingChanged),
          )),
        ),
      )
      |> or_fail_with("Expected to reject another endpoint before sending")
    }),
    it("check negotiation again after reconnect", fn() {
      // Act
      let actual =
        before_send(Some(Recorded(stored())), "service", False, IntegerId(9))
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(TaskUnsupported)))
      |> or_fail_with("Expected to check negotiation again after reconnect")
    }),
    it("block further polls of completed tasks", fn() {
      // Act
      let actual =
        before_send(
          Some(Recorded(TaskSnapshot(..stored(), next: Finished))),
          "service",
          True,
          IntegerId(9),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(TaskUnavailable)))
      |> or_fail_with("Expected to block further polls of completed tasks")
    }),
    it("stop before transport when current authority is lost", fn() {
      // Act
      let actual = denied_poll()
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(TaskUnavailable)))
      |> or_fail_with(
        "Expected to stop before transport when current authority is lost",
      )
    }),
    it(
      "use a fresh ID to read the recorded task without another tools call",
      fn() {
        // Act
        let actual = poll_request(stored())
        // Assert
        actual
        |> should
        |> be_equal(#(IntegerId(9), "tasks/get", "task/α"))
        |> or_fail_with(
          "Expected to use a fresh ID to read the recorded task without another tools call",
        )
      },
    ),
    it("use the latest interval from the time of the new observation", fn() {
      // Act
      let actual = get_step("working", ",\"pollIntervalMs\":755")
      // Assert
      actual
      |> should
      |> be_equal(#(
        Working,
        PollAt(add(from_unix_seconds(2), milliseconds(755))),
      ))
      |> or_fail_with(
        "Expected to use the latest interval from the time of the new observation",
      )
    }),
    it("save the detailed input_required state", fn() {
      // Act
      let actual =
        get_step(
          "input_required",
          ",\"inputRequests\":{\"consent\":{\"method\":\"elicitation/create\",\"params\":{\"mode\":\"form\",\"message\":\"confirm\",\"requestedSchema\":{\"type\":\"object\"}}}}",
        )
      // Assert
      actual
      |> should
      |> be_equal(#(InputRequired, AwaitInput))
      |> or_fail_with("Expected to save the detailed input_required state")
    }),
    it("save the detailed completed state", fn() {
      // Act
      let actual =
        get_step(
          "completed",
          ",\"result\":{\"resultType\":\"complete\",\"content\":[]}",
        )
      // Assert
      actual
      |> should
      |> be_equal(#(Completed, Finished))
      |> or_fail_with("Expected to save the detailed completed state")
    }),
    it("save the detailed failed state", fn() {
      // Act
      let actual =
        get_step(
          "failed",
          ",\"error\":{\"code\":-32603,\"message\":\"failed\"}",
        )
      // Assert
      actual
      |> should
      |> be_equal(#(Failed, Finished))
      |> or_fail_with("Expected to save the detailed failed state")
    }),
    it("save the detailed cancelled state", fn() {
      // Act
      let actual = get_step("cancelled", "")
      // Assert
      actual
      |> should
      |> be_equal(#(Cancelled, Finished))
      |> or_fail_with("Expected to save the detailed cancelled state")
    }),
    it("reject input_required without its required payload", fn() {
      // Act
      let actual = classify(commit(details("input_required", "")))
      // Assert
      actual
      |> should
      |> be_equal("invalid")
      |> or_fail_with(
        "Expected to reject input_required without its required payload",
      )
    }),
    it("reject completed without its required payload", fn() {
      // Act
      let actual = classify(commit(details("completed", "")))
      // Assert
      actual
      |> should
      |> be_equal("invalid")
      |> or_fail_with(
        "Expected to reject completed without its required payload",
      )
    }),
    it("reject failed without its required payload", fn() {
      // Act
      let actual = classify(commit(details("failed", "")))
      // Assert
      actual
      |> should
      |> be_equal("invalid")
      |> or_fail_with("Expected to reject failed without its required payload")
    }),
    it("refuse a different task handle", fn() {
      // Act
      let actual = commit(replace(details("working", ""), "task/α", "other"))
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(TaskBindingChanged)))
      |> or_fail_with("Expected to refuse a different task handle")
    }),
    it("refuse a replacement creation time", fn() {
      // Act
      let actual =
        commit(replace(details("working", ""), "01:00:00", "03:00:00"))
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(TaskBindingChanged)))
      |> or_fail_with("Expected to refuse a replacement creation time")
    }),
    it("reject another creation response on a poll", fn() {
      // Act
      let actual = poll_result(stored(), fields("working", "")).2
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InvalidEnvelope)))
      |> or_fail_with("Expected to reject another creation response on a poll")
    }),
    it("require a complete discriminator on a poll", fn() {
      // Act
      let actual = classify(poll_result(stored(), "{}").2)
      // Assert
      actual
      |> should
      |> be_equal("invalid")
      |> or_fail_with("Expected to require a complete discriminator on a poll")
    }),
    it(
      "return only evidence for a completed task after local cancellation",
      fn() {
        // Arrange
        let snapshot = stored()
        let #(_, _, reply) =
          poll(snapshot, details("completed", ",\"result\":{\"content\":[]}"))
        let late =
          TaskJournal(
            ..journal(Some(Recorded(snapshot))),
            save: fn(previous, next: TaskSnapshot) {
              case previous, next.record.status {
                Some(old), Completed if old == snapshot -> Ok(EvidenceOnly)
                _, _ -> Error(cause(TaskBindingChanged))
              }
            },
          )
        // Act
        let actual =
          record_progress(reply, late, ManualPolling, from_unix_seconds(4))
        // Assert
        actual
        |> should
        |> be_equal(Ok(EvidenceOnly))
        |> or_fail_with(
          "Expected to return only evidence for a completed task after local cancellation",
        )
      },
    ),
    it("refuse to advance on a conflicting store receipt", fn() {
      // Arrange
      let snapshot = stored()
      let #(_, _, reply) = poll(snapshot, details("cancelled", ""))
      let conflict =
        TaskJournal(..journal(Some(Recorded(snapshot))), save: fn(_, _) {
          Ok(Recorded(snapshot))
        })
      // Act
      let actual =
        record_progress(reply, conflict, ManualPolling, from_unix_seconds(4))
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(TaskBindingChanged)))
      |> or_fail_with(
        "Expected to refuse to advance on a conflicting store receipt",
      )
    }),
    it("preserve evidence-only state during recovery", fn() {
      // Act
      let actual = recover_work(origin(), journal(Some(EvidenceOnly)))
      // Assert
      actual
      |> should
      |> be_equal(Ok(Known(EvidenceOnly)))
      |> or_fail_with(
        "Expected to preserve evidence-only state during recovery",
      )
    }),
  ])
}

fn origin() {
  InputKey(binding(), IntegerId(8))
}

fn connect(server, client_tasks, server_tasks) {
  let #(session, transport, wire) = open_transport(server)
  let capabilities = build_client_extensions(client_tasks)
  let advertised = build_server_extensions(server_tasks)
  let probe =
    Discovery(IntegerId(7), "2026-07-28", "Harness", "1.0", capabilities)
  let pending = probe_server(session, probe)
  let _sent = receive_forever(wire)
  let assert Ok(Matched(IntegerId(7))) =
    accept_document(
      transport,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"resultType\":\"complete\",\"supportedVersions\":[\"2026-07-28\"],\"capabilities\":"
        <> advertised
        <> ",\"ttlMs\":3000,\"cacheScope\":\"private\"}}",
    )
  let assert Ok(_) = receive_answer(pending)
  let assert Ok(revision) = load_tool_revision(session)
  #(revision, transport, wire)
}

fn ask(fields, client_tasks, server_tasks) {
  ask_for(fields, client_tasks, server_tasks, binding())
}

fn ask_for(fields, client_tasks, server_tasks, source) {
  let #(revision, transport, wire) =
    connect("service", client_tasks, server_tasks)
  let assert Ok(exchange) = ask_peer(revision, tool(8), source)
  let _sent = receive_forever(wire)
  let assert Ok(Matched(IntegerId(8))) =
    accept_document(
      transport,
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":" <> fields <> "}",
    )
  let result = receive_result(exchange)
  close_transport(transport)
  result
}

fn fields(status, extra) {
  "{\"resultType\":\"task\",\"taskId\":\"task/α\",\"status\":\""
  <> status
  <> "\",\"createdAt\":\"2026-12-26T01:00:00Z\",\"lastUpdatedAt\":\"2026-12-26T01:00:05Z\",\"ttlMs\":null"
  <> extra
  <> "}"
}

fn offer(extra) {
  let assert Ok(TaskCreated(task)) = ask(fields("working", extra), True, True)
  task
}

fn journal(saved) {
  TaskJournal(
    load: fn(_) { Ok(saved) },
    save: fn(_, next) { Ok(Recorded(next)) },
    authorize: fn(_, _, _) { Ok(Nil) },
  )
}

fn stored() {
  let assert Ok(Recorded(snapshot)) =
    record_handle(offer(""), journal(None), ManualPolling, from_unix_seconds(1))
  snapshot
}

fn poll_result(saved: TaskSnapshot, fields) {
  let store = journal(Some(Recorded(saved)))
  let #(revision, transport, wire) = connect("service", True, True)
  let assert Ok(pending) =
    check_state(saved.record.task.origin, revision, store, IntegerId(9))
  let #(id, document) = read_document(receive_forever(wire))
  let assert Ok(Matched(IntegerId(9))) =
    accept_document(
      transport,
      "{\"jsonrpc\":\"2.0\",\"id\":9,\"result\":" <> fields <> "}",
    )
  let reply = receive_poll(pending)
  close_transport(transport)
  #(id, document, reply)
}

fn receive_poll(pending: Poll) {
  let reply = selector_receive_forever(pending.replies)
  demonitor_process(pending.watch)
  reply
}

fn before_send(saved, server, offered, id) {
  let #(revision, transport, _) = connect(server, offered, True)
  let actual = check_state(origin(), revision, journal(saved), id)
  close_transport(transport)
  actual
}

fn get_step(status, extra) {
  let snapshot = stored()
  let #(_, _, reply) = poll(snapshot, details(status, extra))
  let assert Ok(Recorded(saved)) =
    record_progress(
      reply,
      journal(Some(Recorded(snapshot))),
      ManualPolling,
      from_unix_seconds(2),
    )
  #(saved.record.status, saved.next)
}

fn receive_answer(pending: Pending) {
  let result = selector_receive_forever(pending.replies)
  demonitor_process(pending.watch)
  result
}

fn receive_result(exchange: Exchange) {
  let result = selector_receive_forever(exchange.replies)
  demonitor_process(exchange.watch)
  result
}

fn binding() {
  let actor = Actor(ForPerson(Principal("lee", "studio", [])), [])
  let invocation =
    Invocation(
      RunId(nil),
      "call",
      ActionRef(namespace_oid),
      ActionRevision(namespace_url),
      AttemptId(max),
      actor,
      None,
      "lead",
    )
  InputBinding(ServerRef(nil), create_tool_ref(max), invocation)
}

fn tool(id) -> ToolCall(String) {
  let schema = {
    use query <- field("query", string_schema(), "Search term")
    build_schema(query)
  }
  ToolCall(
    IntegerId(id),
    "lookup",
    from_list([#("query", text("York"))]),
    schema,
    fn(_, _) { Ok(Nil) },
  )
}

fn cause(reason) {
  agent_error_to_dream_error(AgentError(
    None,
    None,
    McpFailed("service", reason),
  ))
}

fn details(status, extra) {
  replace(
    fields(status, extra),
    "\"resultType\":\"task\"",
    "\"resultType\":\"complete\"",
  )
}

fn next_step(seed, policy) {
  case record_handle(seed, journal(None), policy, from_unix_seconds(1)) {
    Ok(Recorded(snapshot)) -> Ok(snapshot.next)
    Ok(EvidenceOnly) -> Error(cause(TaskUnavailable))
    Error(reason) -> Error(reason)
  }
}

fn poll(saved, fields) {
  let assert #(id, document, Ok(reply)) = poll_result(saved, fields)
  #(id, document, reply)
}

fn poll_request(saved) {
  let #(id, document, _) = poll(saved, details("working", ""))
  let assert Ok(method) =
    parse(document, decode.field("method", string, success))
  let assert Ok(task) =
    parse(
      document,
      decode.field("params", decode.field("taskId", string, success), success),
    )
  #(id, method, task)
}

fn denied_poll() {
  let #(revision, transport, _) = connect("service", True, True)
  let store =
    TaskJournal(..journal(Some(Recorded(stored()))), authorize: fn(_, _, _) {
      Error(cause(TaskUnavailable))
    })
  let actual = check_state(origin(), revision, store, IntegerId(9))
  close_transport(transport)
  actual
}

fn commit(fields) {
  let previous = stored()
  let #(_, _, reply) = poll(previous, fields)
  record_progress(
    reply,
    journal(Some(Recorded(previous))),
    ManualPolling,
    from_unix_seconds(5),
  )
}

fn classify(result: Result(value, Error(AgentError))) {
  let assert Error(reason) = result
  case get_cause(reason).reason {
    McpFailed("service", InvalidPacket(_)) -> "invalid"
    _ -> "other"
  }
}

fn build_client_extensions(client_tasks) {
  case client_tasks {
    True ->
      from_list([
        #(
          "extensions",
          object([#("io.modelcontextprotocol/tasks", object([]))]),
        ),
      ])
    False -> new()
  }
}

fn build_server_extensions(server_tasks) {
  case server_tasks {
    True -> "{\"extensions\":{\"io.modelcontextprotocol/tasks\":{}}}"
    False -> "{}"
  }
}

fn save_for(source) {
  let assert Ok(TaskCreated(seed)) =
    ask_for(fields("working", ""), True, True, source)
  let assert Ok(Recorded(saved)) =
    record_handle(seed, journal(None), ManualPolling, from_unix_seconds(1))
  saved
}

fn finish_on_fresh_connection(saved) {
  let #(id, _, reply) =
    poll(saved, details("completed", ",\"result\":{\"content\":[]}"))
  let store = journal(Some(Recorded(saved)))
  let assert Ok(Recorded(done)) =
    record_progress(reply, store, ManualPolling, from_unix_seconds(2))
  let task = done.record.task
  let call = task.origin.binding.invocation
  #(
    call.action_ref,
    call.revision,
    call.attempt,
    call.run_id,
    call.call_id,
    task.origin.id,
    id,
    task.id,
  )
}
