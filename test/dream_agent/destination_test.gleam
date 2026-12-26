//// A separate destination process retains effects after the first worker goes
//// away. Its commands are serialized independently of the worker journal.

import dream_agent/action.{
  type ActionRef, type ActionRevision, type AttemptId,
  type DestinationCapabilities, type Lookup, type LookupContext, ActionRef,
  ActionRevision, AttemptId, DestinationCapabilities, Inconclusive,
  LookupContext, Observed, Unsupported,
}
import dream_agent/goal.{
  type Assessment, type EvidenceRef, Assessment, EvidenceRef, NotAssessed,
}
import dream_agent/identity.{RunId}
import dream_agent/schema.{integer_schema}
import dream_agent/tool.{
  type ToolCall, type ToolFailure, type ToolOutput, Rejected, Returned, ToolCall,
  ToolFailure, get_contract, run_lookup, run_tool, set_action_status,
  set_destination_capabilities, text_output, tool,
}
import dream_agent/tool_test.{original_call}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_dns, namespace_oid, nil}
import gleam/erlang/process.{
  type Subject, new_subject, receive_forever, send, spawn,
}
import gleam/list.{find, reverse}

type Entry {
  Entry(
    action: ActionRef,
    revision: ActionRevision,
    attempt: AttemptId,
    amount: Int,
    receipt: EvidenceRef,
  )
}

type Command {
  Write(ToolCall, Int, Subject(Result(ToolOutput, ToolFailure)))
  Read(ActionRef, LookupContext, Subject(Lookup))
  Inspect(Subject(Snapshot))
  Close(Subject(List(Entry)))
}

type Snapshot {
  Snapshot(
    writes: List(AttemptId),
    reads: List(ActionRef),
    assessment: Assessment,
  )
}

type Ledger {
  Ledger(
    requests: Subject(Command),
    capabilities: DestinationCapabilities,
    entries: List(Entry),
    snapshot: Snapshot,
  )
}

pub fn tests() -> TestSuite {
  describe("Independent destination ledger", [
    it(
      "keep the original effect and assessment during an unsupported status check",
      fn() {
        // Arrange
        let caps = DestinationCapabilities(True, True)
        let requests = start_destination(caps)
        let operation = payment(caps)
        lose_receipt(operation, requests)
        // Act
        let actual = observed(operation, requests, original_call().action_ref)
        // Assert
        actual
        |> should
        |> be_equal(#(
          Returned(Unsupported),
          [effect(original_call(), 50)],
          Snapshot([AttemptId(nil)], [], Assessment(NotAssessed, [], [])),
          Snapshot([AttemptId(nil)], [], Assessment(NotAssessed, [], [])),
        ))
        |> or_fail_with(
          "Expected to keep the original effect and assessment during an unsupported status check",
        )
      },
    ),
    it(
      "keep the original effect and assessment during an inconclusive status check",
      fn() {
        // Arrange
        let caps = DestinationCapabilities(True, True)
        let requests = start_destination(caps)
        let operation = payment(caps) |> set_action_status(read: read)
        lose_receipt(operation, requests)
        // Act
        let actual = observed(operation, requests, ActionRef(namespace_dns))
        // Assert
        actual
        |> should
        |> be_equal(#(
          Returned(Inconclusive([])),
          [effect(original_call(), 50)],
          Snapshot([AttemptId(nil)], [], Assessment(NotAssessed, [], [])),
          Snapshot(
            [AttemptId(nil)],
            [ActionRef(namespace_dns)],
            Assessment(NotAssessed, [], []),
          ),
        ))
        |> or_fail_with(
          "Expected to keep the original effect and assessment during an inconclusive status check",
        )
      },
    ),
    it(
      "keep the original effect and assessment during a confirmed status check",
      fn() {
        // Arrange
        let caps = DestinationCapabilities(True, True)
        let requests = start_destination(caps)
        let operation = payment(caps) |> set_action_status(read: read)
        lose_receipt(operation, requests)
        // Act
        let actual = observed(operation, requests, original_call().action_ref)
        // Assert
        actual
        |> should
        |> be_equal(#(
          Returned(Observed([EvidenceRef(nil)])),
          [effect(original_call(), 50)],
          Snapshot([AttemptId(nil)], [], Assessment(NotAssessed, [], [])),
          Snapshot(
            [AttemptId(nil)],
            [original_call().action_ref],
            Assessment(NotAssessed, [], []),
          ),
        ))
        |> or_fail_with(
          "Expected to keep the original effect and assessment during a confirmed status check",
        )
      },
    ),
    it("deduplicate the original write and reject a stale second intent", fn() {
      // Arrange
      let caps = DestinationCapabilities(True, True)
      let requests = start_destination(caps)
      let operation = payment(caps)
      lose_receipt(operation, requests)
      let retry = takeover()
      let outdated =
        ToolCall(
          ..retry,
          action_ref: ActionRef(namespace_dns),
          revision: ActionRevision(nil),
          attempt: AttemptId(max),
        )
      // Act
      let actual = #(
        get_contract(operation).supports_lookup,
        run_tool(operation, retry, requests, arguments: "50"),
        run_tool(operation, outdated, requests, arguments: "50"),
        finish(requests),
      )
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          False,
          Ok(Returned(text_output("confirmed"))),
          Ok(Rejected(ToolFailure("stale"))),
          [effect(original_call(), 50)],
        ),
      )
      |> or_fail_with(
        "Expected to deduplicate the original write and reject a stale second intent",
      )
    }),
    it("deduplicate the original write and accept a stale second intent", fn() {
      // Arrange
      let caps = DestinationCapabilities(True, False)
      let requests = start_destination(caps)
      let operation = payment(caps)
      lose_receipt(operation, requests)
      let retry = takeover()
      let outdated =
        ToolCall(
          ..retry,
          action_ref: ActionRef(namespace_dns),
          revision: ActionRevision(nil),
          attempt: AttemptId(max),
        )
      // Act
      let actual = #(
        get_contract(operation).supports_lookup,
        run_tool(operation, retry, requests, arguments: "50"),
        run_tool(operation, outdated, requests, arguments: "50"),
        finish(requests),
      )
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          False,
          Ok(Returned(text_output("confirmed"))),
          Ok(Returned(text_output("confirmed"))),
          [effect(original_call(), 50), effect(outdated, 50)],
        ),
      )
      |> or_fail_with(
        "Expected to deduplicate the original write and accept a stale second intent",
      )
    }),
    it("repeat the original write and reject a stale second intent", fn() {
      // Arrange
      let caps = DestinationCapabilities(False, True)
      let requests = start_destination(caps)
      let operation = payment(caps)
      lose_receipt(operation, requests)
      let retry = takeover()
      let outdated =
        ToolCall(
          ..retry,
          action_ref: ActionRef(namespace_dns),
          revision: ActionRevision(nil),
          attempt: AttemptId(max),
        )
      // Act
      let actual = #(
        get_contract(operation).supports_lookup,
        run_tool(operation, retry, requests, arguments: "50"),
        run_tool(operation, outdated, requests, arguments: "50"),
        finish(requests),
      )
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          False,
          Ok(Returned(text_output("confirmed"))),
          Ok(Rejected(ToolFailure("stale"))),
          [effect(original_call(), 50), effect(retry, 50)],
        ),
      )
      |> or_fail_with(
        "Expected to repeat the original write and reject a stale second intent",
      )
    }),
    it("repeat the original write and accept a stale second intent", fn() {
      // Arrange
      let caps = DestinationCapabilities(False, False)
      let requests = start_destination(caps)
      let operation = payment(caps)
      lose_receipt(operation, requests)
      let retry = takeover()
      let outdated =
        ToolCall(
          ..retry,
          action_ref: ActionRef(namespace_dns),
          revision: ActionRevision(nil),
          attempt: AttemptId(max),
        )
      // Act
      let actual = #(
        get_contract(operation).supports_lookup,
        run_tool(operation, retry, requests, arguments: "50"),
        run_tool(operation, outdated, requests, arguments: "50"),
        finish(requests),
      )
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          False,
          Ok(Returned(text_output("confirmed"))),
          Ok(Returned(text_output("confirmed"))),
          [effect(original_call(), 50), effect(retry, 50), effect(outdated, 50)],
        ),
      )
      |> or_fail_with(
        "Expected to repeat the original write and accept a stale second intent",
      )
    }),
    it(
      "apply two equal amounts when the caller intends two distinct refunds",
      fn() {
        // Arrange
        let caps = DestinationCapabilities(True, True)
        let requests = start_destination(caps)
        let operation = payment(caps)
        lose_receipt(operation, requests)
        let second =
          ToolCall(
            ..original_call(),
            action_ref: ActionRef(namespace_dns),
            attempt: AttemptId(max),
          )
        // Act
        let actual = #(
          run_tool(operation, second, requests, arguments: "50"),
          finish(requests),
        )
        // Assert
        actual
        |> should
        |> be_equal(
          #(Ok(Returned(text_output("confirmed"))), [
            effect(original_call(), 50),
            effect(second, 50),
          ]),
        )
        |> or_fail_with(
          "Expected to apply two equal amounts when the caller intends two distinct refunds",
        )
      },
    ),
  ])
}

fn start_destination(capabilities: DestinationCapabilities) {
  let ready = new_subject()
  let _worker =
    spawn(fn() {
      let requests = new_subject()
      send(ready, requests)
      run_destination(Ledger(
        requests,
        capabilities,
        [],
        Snapshot([], [], Assessment(NotAssessed, [], [])),
      ))
    })
  receive_forever(ready)
}

fn run_destination(ledger: Ledger) {
  handle_command(receive_forever(ledger.requests), ledger)
}

fn handle_command(command, ledger: Ledger) {
  case command {
    Inspect(reply) -> inspect_ledger(ledger, reply)
    Read(action, context, reply) ->
      observe_ledger(ledger, action, context, reply)
    Write(call, amount, reply) -> apply_write(call, amount, reply, ledger)
    Close(reply) -> send(reply, reverse(ledger.entries))
  }
}

fn inspect_ledger(ledger: Ledger, reply) {
  send(reply, ledger.snapshot)
  run_destination(ledger)
}

fn observe_ledger(ledger: Ledger, action, context, reply) {
  let snapshot =
    Snapshot(..ledger.snapshot, reads: [action, ..ledger.snapshot.reads])
  send(reply, lookup(ledger.entries, action, context))
  run_destination(Ledger(..ledger, snapshot: snapshot))
}

fn reply_then(reply, answer, ledger) {
  send(reply, answer)
  run_destination(ledger)
}

fn apply_write(call: ToolCall, amount, reply, ledger: Ledger) {
  let #(result, next) =
    record(ledger.entries, ledger.capabilities, call, amount)
  reply_then(
    reply,
    result,
    Ledger(
      ..ledger,
      entries: next,
      snapshot: Snapshot(..ledger.snapshot, writes: [
        call.attempt,
        ..ledger.snapshot.writes
      ]),
    ),
  )
}

fn record(
  entries: List(Entry),
  capabilities: DestinationCapabilities,
  call: ToolCall,
  amount: Int,
) {
  let previous = find(entries, fn(entry) { entry.action == call.action_ref })
  let outdated = call.revision != ActionRevision(max)
  resolve_write(
    capabilities.rejects_stale_writes && outdated,
    capabilities.duplicate_protection,
    previous,
    entries,
    call,
    amount,
  )
}

fn resolve_write(stale, protected, previous, entries, call, amount) {
  case stale, protected, previous {
    True, _, _ -> #(Error(ToolFailure("stale")), entries)
    False, True, Ok(_) -> #(Ok(text_output("confirmed")), entries)
    _, _, _ -> #(Ok(text_output("confirmed")), [effect(call, amount), ..entries])
  }
}

fn effect(call: ToolCall, amount: Int) {
  let AttemptId(key) = call.attempt
  Entry(call.action_ref, call.revision, call.attempt, amount, EvidenceRef(key))
}

fn matches_request(entry: Entry, action, context: LookupContext) {
  entry.action == action && entry.revision == context.revision
}

fn lookup(entries: List(Entry), action: ActionRef, context: LookupContext) {
  case find(entries, fn(entry) { matches_request(entry, action, context) }) {
    Ok(entry) -> Observed([entry.receipt])
    Error(Nil) -> Inconclusive([])
  }
}

fn write(amount, call, requests) {
  let result = new_subject()
  send(requests, Write(call, amount, result))
  receive_forever(result)
}

fn read(action, context, requests) {
  let result = new_subject()
  send(requests, Read(action, context, result))
  Ok(receive_forever(result))
}

fn finish(requests) {
  let report = new_subject()
  send(requests, Close(report))
  receive_forever(report)
}

fn payment(capabilities) {
  tool(
    name: "refund",
    description: "Record a refund",
    input: integer_schema(),
    run: write,
  )
  |> set_destination_capabilities(capabilities)
}

fn lose_receipt(operation, requests) {
  let dispatched = new_subject()
  let _worker =
    spawn(fn() {
      let assert Ok(Returned(_)) =
        run_tool(operation, original_call(), requests, arguments: "50")
      send(dispatched, Nil)
    })
  receive_forever(dispatched)
}

fn takeover() {
  ToolCall(
    ..original_call(),
    run_id: RunId(max),
    call_id: "replacement-use",
    attempt: AttemptId(namespace_oid),
  )
}

fn observed(operation, requests, key) {
  let next = takeover()
  let context = LookupContext(next.actor, next.revision, next.call_id)
  let before = inspect_snapshot(requests)
  let evidence = run_lookup(operation, key, context, requests)
  let after = inspect_snapshot(requests)
  #(evidence, finish(requests), before, after)
}

fn inspect_snapshot(requests) {
  let report = new_subject()
  send(requests, Inspect(report))
  receive_forever(report)
}
