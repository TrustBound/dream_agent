import dream_agent/wakeup.{
  type Listener, type ListenerFailure, CapacityAvailable, DiscoveryFailed,
  Notification, OwnershipExpired, OwnershipReleased, SubscriptionFailed,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/list.{reverse}
import gleam/option.{None, Some}
import snippets/wakeup_listener.{connect, revisit}

type Action {
  Listen(channel: String)
  Scan(sql: String)
  End
}

type Session =
  Result(#(Listener(String, String), String), ListenerFailure(String))

const query =
  "SELECT organization, trigger_id, target_id, root_run_id, cause, disposition, claimed_generation, accepted_at FROM agent_ready_wakeups()"

pub fn tests() -> TestSuite {
  describe("Durable work discovery", [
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
