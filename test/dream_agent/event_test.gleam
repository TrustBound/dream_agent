//// Each test uses the public channels and the same mailbox contract as a harness.

import dream_access.{type Principal, Principal}
import dream_agent/action.{ActionRef, AttemptId}
import dream_agent/agent.{agent}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/event.{
  type AccessCheck, type ContentRef, type ContentRow, type Entry, type Update,
  AgentReported, AgentSpawned, ContentRef, ContentRow, ContentStore, Cursor,
  DecisionClosed, DeliverEntry, DraftDelta, Entry, EventId, EvidenceRecorded,
  FeedId, GoalAssessed, OpenFeed, RunFinished, RunStarted, RunWaiting,
  StepFinished, ToolInputDelta, ToolReport, create_checked_text,
}
import dream_agent/goal.{GoalRef}
import dream_agent/identity.{DecisionId, RunId}
import dream_agent/message.{OutcomeUnknown}
import dream_agent/outcome.{
  Completed, DecisionApprovedEdited, ExecutionCancelled, ExecutionCompleted,
  FeedMismatch, HistoryDenied, ModelCallStep, SubscriberUnavailable, TextOutput,
  outcome_to_summary,
}
import dream_agent/replay.{Available, Removed}
import dream_errors.{type Error}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}

import dream_uuid.{
  max, namespace_dns, namespace_oid, namespace_url, namespace_x500, nil,
}
import gleam/erlang/process.{
  type Name, named_subject, new_name, new_subject, receive_forever, register,
  self, send, spawn, unregister,
}
import gleam/option.{type Option, None, Some}
import snippets/developer_diagnostics.{developer_diagnostics}
import snippets/event_content.{read_content}
import snippets/public_updates.{public_updates}
import snippets/read_display.{read_display}
import snippets/route_event.{route_event}

pub fn tests() -> TestSuite {
  let registered = new_name(prefix: "agent_updates")
  let absent = new_name(prefix: "agent_missing")
  let retired = new_name(prefix: "agent_retired")
  let replaced = new_name(prefix: "agent_replaced")
  describe("Scoped run events", [
    it("read the authorized body", fn() {
      // Arrange
      let store =
        ContentStore(
          Ok(Some(ContentRow("sam", scoped_entry(), Available("safe")))),
          resolve_row,
        )

      // Act
      let actual = read_content(scoped_entry(), store, reader())

      // Assert
      actual
      |> should
      |> be_equal(Ok(Some(entry(Available("safe")))))
      |> or_fail_with("Expected to read the authorized body")
    }),

    it("preserve placement after removal", fn() {
      // Arrange
      let store =
        ContentStore(
          Ok(Some(ContentRow("sam", scoped_entry(), Removed))),
          resolve_row,
        )

      // Act
      let actual = read_content(scoped_entry(), store, reader())

      // Assert
      actual
      |> should
      |> be_equal(Ok(Some(entry(Removed))))
      |> or_fail_with("Expected to preserve placement after removal")
    }),

    it("distinguish an authorized miss", fn() {
      // Arrange
      let store = ContentStore(Ok(None), resolve_row)

      // Act
      let actual = read_content(scoped_entry(), store, reader())

      // Assert
      actual
      |> should
      |> be_equal(Ok(None))
      |> or_fail_with("Expected to distinguish an authorized miss")
    }),

    it("return the current access refusal", fn() {
      // Arrange
      let store = ContentStore(Error(denial()), resolve_row)

      // Act
      let actual = read_content(scoped_entry(), store, reader())

      // Assert
      actual
      |> should
      |> be_equal(Error(denial()))
      |> or_fail_with("Expected to return the current access refusal")
    }),

    it("preserve a failed read", fn() {
      // Arrange
      let store = ContentStore(Error(unavailable()), resolve_row)

      // Act
      let actual = read_content(scoped_entry(), store, reader())

      // Assert
      actual
      |> should
      |> be_equal(Error(unavailable()))
      |> or_fail_with("Expected to preserve a failed read")
    }),

    it("reject a foreign organization before storage", fn() {
      // Arrange
      let store = ContentStore(Ok(None), resolve_row)

      // Act
      let actual =
        read_content(entry(ContentRef("blue", namespace_url)), store, reader())

      // Assert
      actual
      |> should
      |> be_equal(Error(content_denial()))
      |> or_fail_with(
        "Expected to reject a foreign organization before storage",
      )
    }),

    it("withhold another reader’s content", fn() {
      // Arrange
      let store =
        ContentStore(
          Ok(Some(ContentRow("lee", scoped_entry(), Available("private")))),
          resolve_row,
        )

      // Act
      let actual = read_content(scoped_entry(), store, reader())

      // Assert
      actual
      |> should
      |> be_equal(Error(content_denial()))
      |> or_fail_with("Expected to withhold another reader’s content")
    }),

    it("reject a substituted feed position", fn() {
      // Arrange
      let store =
        ContentStore(
          Ok(
            Some(ContentRow(
              "sam",
              Entry(..scoped_entry(), cursor: Cursor(feed(), 8)),
              Available("private"),
            )),
          ),
          resolve_row,
        )

      // Act
      let actual = read_content(scoped_entry(), store, reader())

      // Assert
      actual
      |> should
      |> be_equal(Error(content_denial()))
      |> or_fail_with("Expected to reject a substituted feed position")
    }),

    it("reject a different event", fn() {
      // Arrange
      let store =
        ContentStore(
          Ok(
            Some(ContentRow(
              "sam",
              Entry(..scoped_entry(), id: EventId(max)),
              Available("private"),
            )),
          ),
          resolve_row,
        )

      // Act
      let actual = read_content(scoped_entry(), store, reader())

      // Assert
      actual
      |> should
      |> be_equal(Error(content_denial()))
      |> or_fail_with("Expected to reject a different event")
    }),

    it("reject a different run", fn() {
      // Arrange
      let store =
        ContentStore(
          Ok(
            Some(ContentRow(
              "sam",
              Entry(..scoped_entry(), run_id: RunId(max)),
              Available("private"),
            )),
          ),
          resolve_row,
        )

      // Act
      let actual = read_content(scoped_entry(), store, reader())

      // Assert
      actual
      |> should
      |> be_equal(Error(content_denial()))
      |> or_fail_with("Expected to reject a different run")
    }),

    it("reject a substituted payload", fn() {
      // Arrange
      let store =
        ContentStore(
          Ok(
            Some(ContentRow(
              "sam",
              Entry(..scoped_entry(), payload: ContentRef("red", max)),
              Available("private"),
            )),
          ),
          resolve_row,
        )

      // Act
      let actual = read_content(scoped_entry(), store, reader())

      // Assert
      actual
      |> should
      |> be_equal(Error(content_denial()))
      |> or_fail_with("Expected to reject a substituted payload")
    }),

    it("reject a foreign returned reference", fn() {
      // Arrange
      let store =
        ContentStore(
          Ok(
            Some(ContentRow(
              "sam",
              Entry(
                ..scoped_entry(),
                payload: ContentRef("blue", namespace_url),
              ),
              Available("private"),
            )),
          ),
          resolve_row,
        )

      // Act
      let actual = read_content(scoped_entry(), store, reader())

      // Assert
      actual
      |> should
      |> be_equal(Error(content_denial()))
      |> or_fail_with("Expected to reject a foreign returned reference")
    }),

    it("keep equal local steps distinct in parent and child entries", fn() {
      // Arrange
      let payload = StepFinished(4, ModelCallStep)
      let lead =
        Entry(Cursor(feed(), 19), EventId(namespace_url), RunId(nil), payload)
      let child =
        Entry(Cursor(feed(), 20), EventId(namespace_dns), RunId(max), payload)

      // Act
      let actual = deliver_pair(lead, child)

      // Assert
      actual
      |> should
      |> be_equal(#(lead, child))
      |> or_fail_with(
        "Expected the operation to keep equal local steps distinct in parent and child entries",
      )
    }),
    it(
      "use the envelope for the reporting parent and preserve the child reference",
      fn() {
        // Arrange
        let spawned = entry(AgentSpawned(RunId(max), "lead/helper"))
        let reported =
          Entry(
            Cursor(feed(), 8),
            EventId(namespace_oid),
            RunId(nil),
            AgentReported(RunId(max)),
          )

        // Act
        let actual = deliver_pair(spawned, reported)

        // Assert
        actual
        |> should
        |> be_equal(#(spawned, reported))
        |> or_fail_with(
          "Expected the operation to use the envelope for the reporting parent and preserve the child reference",
        )
      },
    ),
    it("deliver the typed completion without the private output", fn() {
      // Arrange
      let result = Completed(TextOutput("unreviewed"))

      // Act
      let actual = send_update(RunFinished(outcome_to_summary(result)))

      // Assert
      actual
      |> should
      |> be_equal(entry(RunFinished(ExecutionCompleted)))
      |> or_fail_with(
        "Expected the operation to deliver the typed completion without the private output",
      )
    }),
    it("retain the edited approval disposition", fn() {
      // Arrange
      let payload =
        DecisionClosed(DecisionId(namespace_url), DecisionApprovedEdited)

      // Act
      let actual = send_update(payload)

      // Assert
      actual
      |> should
      |> be_equal(entry(payload))
      |> or_fail_with(
        "Expected the operation to retain the edited approval disposition",
      )
    }),
    it("keep a goal assessment separate from execution", fn() {
      // Arrange
      let payload = GoalAssessed(GoalRef(namespace_url))

      // Act
      let actual = send_update(payload)

      // Assert
      actual
      |> should
      |> be_equal(entry(payload))
      |> or_fail_with(
        "Expected the operation to keep a goal assessment separate from execution",
      )
    }),
    it("carry a reviewed text update", fn() {
      // Arrange
      let payload = create_release("approved")

      // Act
      let actual = send_update(payload)

      // Assert
      actual
      |> should
      |> be_equal(entry(payload))
      |> or_fail_with("Expected the operation to carry a reviewed text update")
    }),
    it("recover the exact checked display value after delivery", fn() {
      // Arrange
      let delivered = send_update(create_release("Hello 👋\nReady"))

      // Act
      let actual = read_display(delivered.payload)

      // Assert
      actual
      |> should
      |> be_equal(Some("Hello 👋\nReady"))
      |> or_fail_with("The checked text must survive delivery intact")
    }),
    it("expose no display value from a progress label", fn() {
      // Arrange
      let delivered = send_update(RunStarted("assistant"))

      // Act
      let actual = read_display(delivered.payload)

      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with("Progress metadata is separate from checked output")
    }),
    it("keep completed output out of the public disposition", fn() {
      // Arrange
      let status = outcome_to_summary(Completed(TextOutput("private")))
      let delivered = send_update(RunFinished(status))

      // Act
      let actual = read_display(delivered.payload)

      // Assert
      actual
      |> should
      |> be_equal(None)
      |> or_fail_with("Completion never authorizes the raw response")
    }),
    it("retain an authorized display label", fn() {
      // Arrange
      let payload = RunStarted("translator")

      // Act
      let actual = send_update(payload)

      // Assert
      actual
      |> should
      |> be_equal(entry(payload))
      |> or_fail_with(
        "Expected the operation to retain an authorized display label",
      )
    }),
    it("deliver late evidence without changing a cancellation to success", fn() {
      // Arrange
      let cancelled = entry(RunFinished(ExecutionCancelled))
      let evidence =
        Entry(
          Cursor(feed(), 8),
          EventId(namespace_x500),
          RunId(nil),
          EvidenceRecorded(ActionRef(namespace_url)),
        )

      // Act
      let actual = deliver_pair(cancelled, evidence)

      // Assert
      actual
      |> should
      |> be_equal(#(cancelled, evidence))
      |> or_fail_with(
        "Expected the operation to deliver late evidence without changing a cancellation to success",
      )
    }),
    it("deliver draft text on the diagnostic subject", fn() {
      // Arrange
      let payload = DraftDelta("draft")

      // Act
      let actual = send_diagnostic(payload)

      // Assert
      actual
      |> should
      |> be_equal(entry(payload))
      |> or_fail_with(
        "Expected the operation to deliver draft text on the diagnostic subject",
      )
    }),
    it("retain the provider correlation on private fragments", fn() {
      // Arrange
      let payload = ToolInputDelta("call", "{")

      // Act
      let actual = send_diagnostic(payload)

      // Assert
      actual
      |> should
      |> be_equal(entry(payload))
      |> or_fail_with(
        "Expected the operation to retain the provider correlation on private fragments",
      )
    }),
    it("preserve an uncertain disposition by attempt", fn() {
      // Arrange
      let payload = ToolReport(AttemptId(namespace_oid), OutcomeUnknown)

      // Act
      let actual = send_diagnostic(payload)

      // Assert
      actual
      |> should
      |> be_equal(entry(payload))
      |> or_fail_with(
        "Expected the operation to preserve an uncertain disposition by attempt",
      )
    }),
    it(
      "check the exact reader and feed on opening and each entry before sending",
      fn() {
        // Arrange
        let first = entry(RunWaiting)
        let second =
          Entry(
            Cursor(feed(), 8),
            EventId(namespace_x500),
            RunId(max),
            StepFinished(4, ModelCallStep),
          )

        // Act
        let actual = observe_delivery(first, second)

        // Assert
        actual
        |> should
        |> be_equal(#(
          [
            #(reader(), OpenFeed(feed())),
            #(reader(), DeliverEntry(first)),
            #(reader(), DeliverEntry(second)),
          ],
          first,
          second,
        ))
        |> or_fail_with(
          "Expected the operation to check the exact reader and feed on opening and each entry before sending",
        )
      },
    ),
    it("propagate a denied public subscription", fn() {
      // Act
      let actual = public_updates(feed(), deny, by: reader(), to: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(denial()))
      |> or_fail_with(
        "Expected the operation to propagate a denied public subscription",
      )
    }),
    it("require diagnostic access even for an existing public subscriber", fn() {
      // Arrange
      let assert Ok(_) =
        public_updates(feed(), allow, by: reader(), to: new_subject())

      // Act
      let actual =
        developer_diagnostics(feed(), deny, by: reader(), to: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(Error(denial()))
      |> or_fail_with(
        "Expected the operation to require diagnostic access even for an existing public subscriber",
      )
    }),
    it("withhold an update when source access changes after opening", fn() {
      // Act
      let actual = refuse_update()

      // Assert
      actual
      |> should
      |> be_equal(#(Error(denial()), entry(RunWaiting)))
      |> or_fail_with(
        "Expected the operation to withhold an update when source access changes after opening",
      )
    }),
    it("prevent a revoked diagnostic from reaching its old reader", fn() {
      // Act
      let actual = revoke_diagnostic()

      // Assert
      actual
      |> should
      |> be_equal(#(Error(denial()), entry(DraftDelta("sentinel"))))
      |> or_fail_with(
        "Expected the operation to prevent a revoked diagnostic from reaching its old reader",
      )
    }),
    it("withhold a live child diagnostic after a permitted parent replay", fn() {
      // Arrange
      let decisions = new_subject()
      let inbox = new_subject()
      let parent = entry(DraftDelta("permitted"))
      let child =
        Entry(
          Cursor(feed(), 8),
          EventId(namespace_url),
          RunId(max),
          DraftDelta("private"),
        )
      let authorize = fn(_, check) {
        case check {
          OpenFeed(_) -> Ok(Nil)
          DeliverEntry(_) -> receive_forever(decisions)
        }
      }
      let assert Ok(subscription) =
        developer_diagnostics(feed(), authorize, by: reader(), to: inbox)
      // Act
      send(decisions, Ok(Nil))
      let replay = route_event(subscription, parent)
      send(decisions, Error(denial()))
      let live = route_event(subscription, child)
      let sentinel = entry(DraftDelta("sentinel"))
      send(inbox, sentinel)
      send(inbox, sentinel)
      let actual = #(
        replay,
        live,
        receive_forever(inbox),
        receive_forever(inbox),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(Nil), Error(denial()), parent, sentinel))
      |> or_fail_with("Expected only the replayed parent before the end marker")
    }),
    it("reject a foreign cursor before consulting the delivery policy", fn() {
      // Act
      let actual = foreign_feed()

      // Assert
      actual
      |> should
      |> be_equal(#(Error(mismatch()), entry(RunWaiting)))
      |> or_fail_with(
        "Expected the operation to reject a foreign cursor before consulting the delivery policy",
      )
    }),
    it("deliver the exact entry to a registered subject", fn() {
      // Act
      let actual = named_delivery(registered)

      // Assert
      actual
      |> should
      |> be_equal(entry(RunWaiting))
      |> or_fail_with(
        "Expected the operation to deliver the exact entry to a registered subject",
      )
    }),
    it("fail opening an unregistered subject without a panic", fn() {
      // Act
      let actual =
        public_updates(feed(), allow, by: reader(), to: named_subject(absent))

      // Assert
      actual
      |> should
      |> be_equal(Error(unavailable()))
      |> or_fail_with(
        "Expected the operation to fail opening an unregistered subject without a panic",
      )
    }),
    it("fail a delivery after the recipient unregisters", fn() {
      // Arrange
      let channel = retired_channel(retired)

      // Act
      let actual = route_event(channel, entry(RunWaiting))

      // Assert
      actual
      |> should
      |> be_equal(Error(unavailable()))
      |> or_fail_with(
        "Expected the operation to fail a delivery after the recipient unregisters",
      )
    }),
    it("keep the replacement process from receiving the old subscription", fn() {
      // Act
      let actual = replace_owner(replaced)

      // Assert
      actual
      |> should
      |> be_equal(#(Error(unavailable()), entry(RunWaiting)))
      |> or_fail_with(
        "Expected the operation to keep the replacement process from receiving the old subscription",
      )
    }),
  ])
}

fn feed() {
  FeedId(namespace_dns)
}

fn reader() {
  Principal("sam", "red", ["viewer"])
}

fn entry(payload: payload) -> Entry(payload) {
  Entry(Cursor(feed(), 7), EventId(namespace_oid), RunId(nil), payload)
}

fn denial() {
  agent_error_to_dream_error(AgentError(
    None,
    None,
    HistoryDenied("access changed"),
  ))
}

fn unavailable() {
  agent_error_to_dream_error(AgentError(None, None, SubscriberUnavailable))
}

fn mismatch() {
  agent_error_to_dream_error(AgentError(Some(RunId(nil)), None, FeedMismatch))
}

fn allow(
  _reader: Principal,
  _check: AccessCheck(payload),
) -> Result(Nil, Error(AgentError)) {
  Ok(Nil)
}

fn deny(
  _reader: Principal,
  _check: AccessCheck(payload),
) -> Result(Nil, Error(AgentError)) {
  Error(denial())
}

fn revoked(
  _reader: Principal,
  check: AccessCheck(payload),
) -> Result(Nil, Error(AgentError)) {
  case check {
    OpenFeed(_) -> Ok(Nil)
    DeliverEntry(_) -> Error(denial())
  }
}

fn send_update(payload: Update) {
  let inbox = new_subject()
  let assert Ok(subscription) =
    public_updates(feed(), allow, by: reader(), to: inbox)
  let assert Ok(Nil) = route_event(subscription, entry(payload))
  receive_forever(inbox)
}

fn send_diagnostic(payload) {
  let inbox = new_subject()
  let assert Ok(subscription) =
    developer_diagnostics(feed(), allow, by: reader(), to: inbox)
  let assert Ok(Nil) = route_event(subscription, entry(payload))
  receive_forever(inbox)
}

fn deliver_pair(first: Entry(Update), second: Entry(Update)) {
  let inbox = new_subject()
  let assert Ok(subscription) =
    public_updates(feed(), allow, by: reader(), to: inbox)
  let assert Ok(Nil) = route_event(subscription, first)
  let assert Ok(Nil) = route_event(subscription, second)
  #(receive_forever(inbox), receive_forever(inbox))
}

fn observe_delivery(first: Entry(Update), second: Entry(Update)) {
  let checks = new_subject()
  let inbox = new_subject()
  let assert Ok(subscription) =
    public_updates(
      feed(),
      fn(person, check) {
        send(checks, #(person, check))
        Ok(Nil)
      },
      by: reader(),
      to: inbox,
    )
  let assert Ok(Nil) = route_event(subscription, first)
  let assert Ok(Nil) = route_event(subscription, second)
  #(
    [receive_forever(checks), receive_forever(checks), receive_forever(checks)],
    receive_forever(inbox),
    receive_forever(inbox),
  )
}

// Send a marker from the same process to detect an earlier unauthorized
// delivery deterministically, without a timed mailbox poll.
fn refuse_update() {
  let inbox = new_subject()
  let assert Ok(subscription) =
    public_updates(feed(), revoked, by: reader(), to: inbox)
  let result = route_event(subscription, entry(create_release("withdrawn")))
  send(inbox, entry(RunWaiting))
  #(result, receive_forever(inbox))
}

fn revoke_diagnostic() {
  let inbox = new_subject()
  let assert Ok(subscription) =
    developer_diagnostics(feed(), revoked, by: reader(), to: inbox)
  let result = route_event(subscription, entry(DraftDelta("private")))
  send(inbox, entry(DraftDelta("sentinel")))
  #(result, receive_forever(inbox))
}

fn foreign_feed() {
  let inbox = new_subject()
  let assert Ok(subscription) =
    public_updates(feed(), revoked, by: reader(), to: inbox)
  let foreign =
    Entry(
      Cursor(FeedId(max), 7),
      EventId(namespace_oid),
      RunId(nil),
      create_release("other"),
    )
  let result = route_event(subscription, foreign)
  send(inbox, entry(RunWaiting))
  #(result, receive_forever(inbox))
}

fn named_delivery(name: Name(Entry(Update))) {
  let assert Ok(Nil) = register(self(), name)
  let inbox = named_subject(name)
  let assert Ok(channel) =
    public_updates(feed(), allow, by: reader(), to: inbox)
  let assert Ok(Nil) = route_event(channel, entry(RunWaiting))
  let message = receive_forever(inbox)
  let assert Ok(Nil) = unregister(name)
  message
}

fn retired_channel(name: Name(Entry(Update))) {
  let assert Ok(Nil) = register(self(), name)
  let assert Ok(channel) =
    public_updates(feed(), allow, by: reader(), to: named_subject(name))
  let assert Ok(Nil) = unregister(name)
  channel
}

fn replace_owner(name: Name(Entry(Update))) {
  let ready = new_subject()
  let _pid = spawn(fn() { send(ready, retired_channel(name)) })
  let old = receive_forever(ready)
  let assert Ok(Nil) = register(self(), name)
  let inbox = named_subject(name)
  let result = route_event(old, entry(create_release("private")))
  send(inbox, entry(RunWaiting))
  let message = receive_forever(inbox)
  let assert Ok(Nil) = unregister(name)
  #(result, message)
}

fn create_release(text: String) -> Update {
  let assert Ok(update) = create_checked_text(agent(name: "display"), text)
  update
}

fn scoped_entry() {
  entry(ContentRef("red", namespace_url))
}

fn resolve_row(
  result: Result(Option(ContentRow(String)), Error(AgentError)),
  person: Principal,
  requested: Entry(ContentRef),
) -> Result(Option(ContentRow(String)), Error(AgentError)) {
  let assert True = person == reader()
  let assert True = requested == scoped_entry()
  result
}

fn content_denial() {
  agent_error_to_dream_error(AgentError(
    None,
    None,
    HistoryDenied("Content access denied"),
  ))
}
