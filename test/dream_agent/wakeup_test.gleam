import dream_agent/outcome.{Automatic, Manual}
import dream_agent/wakeup.{
  type ClaimFailure, type ClaimOutcome, type CommitFailure, type Listener,
  type ListenerFailure, AdmissionFailed, AwaitingCapacity, CapacityAvailable,
  ClaimMissed, ClaimRejected, ClaimStore, ClaimUnconfirmed, Claimed,
  CommitUnknown, DiscoveryFailed, HistoricalClaim, ManualClaim, NoCapacity,
  Notification, OwnershipExpired, OwnershipReleased, ReceiptLookupFailed,
  ReceiptMismatch, ReleaseFailed, ReservationFailed, RolledBack,
  StartUnconfirmed, SubscriptionFailed, WorkUnavailable, WorkerStarted,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/list.{reverse}
import gleam/option.{type Option, None, Some}
import snippets/claim_history.{claim_history}
import snippets/claim_work.{claim_work}
import snippets/drive_claim.{drive_claim}
import snippets/wakeup_listener.{connect, revisit}

type Action {
  Listen(channel: String)
  Scan(sql: String)
  Reserve(target: String)
  Commit(target: String, slot: String)
  Release(slot: String)
  End
}

type Session =
  Result(#(Listener(String, String), String), ListenerFailure(String))

const query =
  "SELECT organization, trigger_id, target_id, root_run_id, cause, disposition, claimed_generation, accepted_at FROM agent_ready_wakeups() UNION ALL SELECT w.organization, w.trigger_id, w.target_id, w.root_run_id, w.cause, w.disposition, w.claimed_generation, w.accepted_at FROM agent_wakeups w JOIN agent_run_trees t ON (t.organization,t.root_run_id)=(w.organization,w.root_run_id) WHERE w.disposition='claimed' AND (w.claimed_generation<t.generation OR (w.claimed_generation=t.generation AND (t.owner IS NULL OR t.lease_until<=statement_timestamp())))"

pub fn tests() -> TestSuite {
  describe("Durable work discovery", [
    it("preserve manual advancement", fn() {
      // Arrange
      let store =
        ClaimStore(
          fn(_) { Ok(Some("held")) },
          fn(_, _) { Ok(Some(#(Manual, "proof"))) },
          fn(_) { panic },
        )
      // Act
      let actual = drive_claim("work", store, fn(_, _) { panic })
      // Assert
      actual
      |> should
      |> be_equal(Ok(ManualClaim("held", "proof")))
      |> or_fail_with("Expected the driver to preserve manual advancement")
    }),
    it("deliver confirmed automatic work", fn() {
      // Arrange
      let store =
        ClaimStore(
          fn(_) { Ok(Some("held")) },
          fn(_, _) { Ok(Some(#(Automatic, "proof"))) },
          fn(_) { panic },
        )
      // Act
      let actual = drive_claim("work", store, fn(_, _) { Ok(Nil) })
      // Assert
      actual
      |> should
      |> be_equal(Ok(WorkerStarted("held", "proof")))
      |> or_fail_with("Expected the driver to deliver confirmed automatic work")
    }),
    it("retain the slot on uncertain startup", fn() {
      // Arrange
      let store =
        ClaimStore(
          fn(_) { Ok(Some("held")) },
          fn(_, _) { Ok(Some(#(Automatic, "proof"))) },
          fn(_) { panic },
        )
      // Act
      let actual = drive_claim("work", store, fn(_, _) { Error("lost") })
      // Assert
      actual
      |> should
      |> be_equal(Error(StartUnconfirmed("held", "proof", "lost")))
      |> or_fail_with(
        "Expected the driver to retain the slot on uncertain startup",
      )
    }),
    it("withhold an unconfirmed admission", fn() {
      // Arrange
      let store =
        ClaimStore(
          fn(_) { Ok(Some("held")) },
          fn(_, _) { Error(CommitUnknown("lost")) },
          fn(_) { panic },
        )
      // Act
      let actual = drive_claim("work", store, fn(_, _) { panic })
      // Assert
      actual
      |> should
      |> be_equal(Error(AdmissionFailed(ClaimUnconfirmed("held", "lost"))))
      |> or_fail_with(
        "Expected the driver to withhold an unconfirmed admission",
      )
    }),
    it("leave blocked work queued", fn() {
      // Arrange
      let store =
        ClaimStore(fn(_) { Ok(None) }, fn(_, _) { panic }, fn(_) { panic })
      // Act
      let actual = drive_claim("work", store, fn(_, _) { panic })
      // Assert
      actual
      |> should
      |> be_equal(Ok(AwaitingCapacity))
      |> or_fail_with("Expected the driver to leave blocked work queued")
    }),
    it("skip a released miss", fn() {
      // Arrange
      let store =
        ClaimStore(fn(_) { Ok(Some("held")) }, fn(_, _) { Ok(None) }, fn(_) {
          Ok(Nil)
        })
      // Act
      let actual = drive_claim("work", store, fn(_, _) { panic })
      // Assert
      actual
      |> should
      |> be_equal(Ok(WorkUnavailable))
      |> or_fail_with("Expected the driver to skip a released miss")
    }),
    it(
      "retain the reservation and original error alongside a historical receipt",
      fn() {
        // Arrange
        let problem: ClaimFailure(String, String) =
          ClaimUnconfirmed("held", "lost")
        // Act
        let actual =
          claim_history(problem, fn(slot) { Ok(Some(#(slot, "generation"))) })
        // Assert
        actual
        |> should
        |> be_equal(Ok(HistoricalClaim("held", "generation", "lost")))
        |> or_fail_with(
          "Expected recovery to retain the reservation and original error alongside a historical receipt",
        )
      },
    ),
    it("keep a missing receipt unresolved", fn() {
      // Arrange
      let problem: ClaimFailure(String, String) =
        ClaimUnconfirmed("held", "lost")
      // Act
      let actual = claim_history(problem, fn(_) { Ok(None) })
      // Assert
      actual
      |> should
      |> be_equal(Error(problem))
      |> or_fail_with("Expected recovery to keep a missing receipt unresolved")
    }),
    it("withhold a different reservation and its receipt", fn() {
      // Arrange
      let problem: ClaimFailure(String, String) =
        ClaimUnconfirmed("held", "lost")
      // Act
      let actual =
        claim_history(problem, fn(_) { Ok(Some(#("other", "private"))) })
      // Assert
      actual
      |> should
      |> be_equal(Error(ReceiptMismatch("held", "lost")))
      |> or_fail_with(
        "Expected recovery to withhold a different reservation and its receipt",
      )
    }),
    it(
      "preserve both the receipt lookup error and the lost acknowledgement",
      fn() {
        // Arrange
        let problem: ClaimFailure(String, String) =
          ClaimUnconfirmed("held", "lost")
        // Act
        let actual = claim_history(problem, fn(_) { Error("offline") })
        // Assert
        actual
        |> should
        |> be_equal(Error(ReceiptLookupFailed("held", "offline", "lost")))
        |> or_fail_with(
          "Expected recovery to preserve both the receipt lookup error and the lost acknowledgement",
        )
      },
    ),
    it("skip receipt lookup for a confirmed rollback", fn() {
      // Arrange
      let problem: ClaimFailure(String, String) = ClaimRejected("rollback")
      // Act
      let actual = claim_history(problem, fn(_) { panic as "unexpected lookup" })
      // Assert
      actual
      |> should
      |> be_equal(Error(problem))
      |> or_fail_with(
        "Expected recovery to skip receipt lookup for a confirmed rollback",
      )
    }),
    it("leave the queue untouched when capacity is exhausted", fn() {
      // Arrange
      let reservation = Ok(None)
      let transaction = Ok(Some("generation"))
      let release = Ok(Nil)
      // Act
      let actual = attempt_claim(reservation, transaction, release)
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(NoCapacity), [Reserve("trigger")]))
      |> or_fail_with(
        "Expected to leave the queue untouched when capacity is exhausted",
      )
    }),
    it("return a capacity error before opening a claim", fn() {
      // Arrange
      let reservation = Error("unavailable")
      let transaction = Ok(Some("generation"))
      let release = Ok(Nil)
      // Act
      let actual = attempt_claim(reservation, transaction, release)
      // Assert
      actual
      |> should
      |> be_equal(
        #(Error(ReservationFailed("unavailable")), [Reserve("trigger")]),
      )
      |> or_fail_with(
        "Expected to return a capacity error before opening a claim",
      )
    }),
    it("transfer the reservation with the committed receipt", fn() {
      // Arrange
      let reservation = Ok(Some("reservation"))
      let transaction = Ok(Some("generation"))
      let release = Ok(Nil)
      // Act
      let actual = attempt_claim(reservation, transaction, release)
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(Claimed("reservation", "generation")), [
          Reserve("trigger"),
          Commit("trigger", "reservation"),
        ]),
      )
      |> or_fail_with(
        "Expected to transfer the reservation with the committed receipt",
      )
    }),
    it("release unused capacity after missing a locked row", fn() {
      // Arrange
      let reservation = Ok(Some("reservation"))
      let transaction = Ok(None)
      let release = Ok(Nil)
      // Act
      let actual = attempt_claim(reservation, transaction, release)
      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(ClaimMissed), [
          Reserve("trigger"),
          Commit("trigger", "reservation"),
          Release("reservation"),
        ]),
      )
      |> or_fail_with(
        "Expected to release unused capacity after missing a locked row",
      )
    }),
    it("return capacity and preserve a rolled back claim error", fn() {
      // Arrange
      let reservation = Ok(Some("reservation"))
      let transaction = Error(RolledBack("stale"))
      let release = Ok(Nil)
      // Act
      let actual = attempt_claim(reservation, transaction, release)
      // Assert
      actual
      |> should
      |> be_equal(
        #(Error(ClaimRejected("stale")), [
          Reserve("trigger"),
          Commit("trigger", "reservation"),
          Release("reservation"),
        ]),
      )
      |> or_fail_with(
        "Expected to return capacity and preserve a rolled back claim error",
      )
    }),
    it("retain the reservation after a lost claim acknowledgement", fn() {
      // Arrange
      let reservation = Ok(Some("reservation"))
      let transaction = Error(CommitUnknown("lost"))
      let release = Ok(Nil)
      // Act
      let actual = attempt_claim(reservation, transaction, release)
      // Assert
      actual
      |> should
      |> be_equal(
        #(Error(ClaimUnconfirmed("reservation", "lost")), [
          Reserve("trigger"),
          Commit("trigger", "reservation"),
        ]),
      )
      |> or_fail_with(
        "Expected to retain the reservation after a lost claim acknowledgement",
      )
    }),
    it("preserve failed release evidence on a claim miss", fn() {
      // Arrange
      let reservation = Ok(Some("reservation"))
      let transaction = Ok(None)
      let release = Error("unavailable")
      // Act
      let actual = attempt_claim(reservation, transaction, release)
      // Assert
      actual
      |> should
      |> be_equal(
        #(Error(ReleaseFailed("reservation", "unavailable", None)), [
          Reserve("trigger"),
          Commit("trigger", "reservation"),
          Release("reservation"),
        ]),
      )
      |> or_fail_with(
        "Expected to preserve failed release evidence on a claim miss",
      )
    }),
    it("preserve both rollback and release failures", fn() {
      // Arrange
      let reservation = Ok(Some("reservation"))
      let transaction = Error(RolledBack("stale"))
      let release = Error("unavailable")
      // Act
      let actual = attempt_claim(reservation, transaction, release)
      // Assert
      actual
      |> should
      |> be_equal(
        #(Error(ReleaseFailed("reservation", "unavailable", Some("stale"))), [
          Reserve("trigger"),
          Commit("trigger", "reservation"),
          Release("reservation"),
        ]),
      )
      |> or_fail_with("Expected to preserve both rollback and release failures")
    }),
    it("commit the subscription before the first discovery", fn() {
      // Act
      let actual = attempt(Ok(Nil), Ok("ready"))

      // Assert
      actual
      |> should
      |> be_equal(#(Ok("ready"), [Listen("dream_agent_wakeups"), Scan(query)]))
      |> or_fail_with(
        "Expected the operation to commit the subscription before the first discovery",
      )
    }),
    it("leave discovery untouched after a subscription error", fn() {
      // Act
      let actual = attempt(Error("lost"), Ok("unread"))

      // Assert
      actual
      |> should
      |> be_equal(
        #(Error(SubscriptionFailed("lost")), [Listen("dream_agent_wakeups")]),
      )
      |> or_fail_with(
        "Expected the operation to leave discovery untouched after a subscription error",
      )
    }),
    it("return the original discovery failure after registering", fn() {
      // Act
      let actual = attempt(Ok(Nil), Error("denied"))

      // Assert
      actual
      |> should
      |> be_equal(
        #(Error(DiscoveryFailed("denied")), [
          Listen("dream_agent_wakeups"),
          Scan(query),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to return the original discovery failure after registering",
      )
    }),
    it("start discovery again after losing a connection", fn() {
      // Arrange
      let assert #(Error(DiscoveryFailed("lost")), _) =
        attempt(Ok(Nil), Error("lost"))

      // Act
      let actual = attempt(Ok(Nil), Ok("missed"))

      // Assert
      actual
      |> should
      |> be_equal(#(Ok("missed"), [Listen("dream_agent_wakeups"), Scan(query)]))
      |> or_fail_with(
        "Expected the operation to start discovery again after losing a connection",
      )
    }),
    it("ignore another channel", fn() {
      // Arrange
      let events = new_subject()
      let assert Ok(#(listener, _)) = session(events, Ok(Nil), Ok("pending"))
      let assert [Listen(_), Scan(_)] = observed(events)

      // Act
      let actual = #(
        revisit(listener, Notification("elsewhere")),
        observed(events),
      )

      // Assert
      actual
      |> should
      |> be_equal(#(Ok(None), []))
      |> or_fail_with("Expected the operation to ignore another channel")
    }),
    it("discover after a notification", fn() {
      // Arrange
      let events = new_subject()
      let assert Ok(#(listener, _)) = session(events, Ok(Nil), Ok("pending"))
      let assert [Listen(_), Scan(_)] = observed(events)

      // Act
      let actual = #(
        revisit(listener, Notification("dream_agent_wakeups")),
        observed(events),
      )

      // Assert
      actual
      |> should
      |> be_equal(#(Ok(Some("pending")), [Scan(query)]))
      |> or_fail_with("Expected the operation to discover after a notification")
    }),
    it("discover after capacity registration", fn() {
      // Arrange
      let events = new_subject()
      let assert Ok(#(listener, _)) = session(events, Ok(Nil), Ok("pending"))
      let assert [Listen(_), Scan(_)] = observed(events)

      // Act
      let actual = #(revisit(listener, CapacityAvailable), observed(events))

      // Assert
      actual
      |> should
      |> be_equal(#(Ok(Some("pending")), [Scan(query)]))
      |> or_fail_with(
        "Expected the operation to discover after capacity registration",
      )
    }),
    it("discover after release", fn() {
      // Arrange
      let events = new_subject()
      let assert Ok(#(listener, _)) = session(events, Ok(Nil), Ok("pending"))
      let assert [Listen(_), Scan(_)] = observed(events)

      // Act
      let actual = #(revisit(listener, OwnershipReleased), observed(events))

      // Assert
      actual
      |> should
      |> be_equal(#(Ok(Some("pending")), [Scan(query)]))
      |> or_fail_with("Expected the operation to discover after release")
    }),
    it("discover after expiry", fn() {
      // Arrange
      let events = new_subject()
      let assert Ok(#(listener, _)) = session(events, Ok(Nil), Ok("pending"))
      let assert [Listen(_), Scan(_)] = observed(events)

      // Act
      let actual = #(revisit(listener, OwnershipExpired), observed(events))

      // Assert
      actual
      |> should
      |> be_equal(#(Ok(Some("pending")), [Scan(query)]))
      |> or_fail_with("Expected the operation to discover after expiry")
    }),
    it("read current work even on a repeated hint", fn() {
      // Arrange
      let queue = new_subject()
      send(queue, Ok("initial"))
      send(queue, Ok("first"))
      send(queue, Ok("second"))
      let assert Ok(#(listener, "initial")) =
        connect(fn(_) { Ok(Nil) }, fn(_) { receive_forever(queue) })
      let assert Ok(Some("first")) =
        revisit(listener, Notification("dream_agent_wakeups"))

      // Act
      let actual = revisit(listener, Notification("dream_agent_wakeups"))

      // Assert
      actual
      |> should
      |> be_equal(Ok(Some("second")))
      |> or_fail_with(
        "Expected the operation to read current work even on a repeated hint",
      )
    }),
    it("propagate a failed discovery after connection loss", fn() {
      // Arrange
      let queue = new_subject()
      send(queue, Ok("initial"))
      send(queue, Ok("first"))
      send(queue, Error("lost"))
      let assert Ok(#(listener, "initial")) =
        connect(fn(_) { Ok(Nil) }, fn(_) { receive_forever(queue) })
      let assert Ok(Some("first")) =
        revisit(listener, Notification("dream_agent_wakeups"))

      // Act
      let actual = revisit(listener, Notification("dream_agent_wakeups"))

      // Assert
      actual
      |> should
      |> be_equal(Error(DiscoveryFailed("lost")))
      |> or_fail_with(
        "Expected the operation to propagate a failed discovery after connection loss",
      )
    }),
  ])
}

fn session(
  actions: Subject(Action),
  subscription: Result(Nil, String),
  work: Result(String, String),
) -> Session {
  connect(
    fn(channel) {
      send(actions, Listen(channel))
      subscription
    },
    fn(sql) {
      send(actions, Scan(sql))
      work
    },
  )
}

fn attempt(
  subscription: Result(Nil, String),
  work: Result(String, String),
) -> #(Result(String, ListenerFailure(String)), List(Action)) {
  let events = new_subject()
  let result = session(events, subscription, work)
  let initial = case result {
    Ok(#(_, ready)) -> Ok(ready)
    Error(cause) -> Error(cause)
  }
  #(initial, observed(events))
}

fn observed(events: Subject(Action)) -> List(Action) {
  send(events, End)
  collect(events, [])
}

fn collect(events: Subject(Action), previous: List(Action)) -> List(Action) {
  case receive_forever(events) {
    End -> reverse(previous)
    event -> collect(events, [event, ..previous])
  }
}

fn attempt_claim(
  reservation: Result(Option(String), String),
  transaction: Result(Option(String), CommitFailure(String)),
  release: Result(Nil, String),
) -> #(
  Result(ClaimOutcome(String, String), ClaimFailure(String, String)),
  List(Action),
) {
  let events = new_subject()
  let store =
    ClaimStore(
      fn(target) {
        send(events, Reserve(target))
        reservation
      },
      fn(target, slot) {
        send(events, Commit(target, slot))
        transaction
      },
      fn(slot) {
        send(events, Release(slot))
        release
      },
    )
  let result = claim_work("trigger", store)
  #(result, observed(events))
}
