import dream_access.{
  Actor, AllRows, ForPerson, NoAudience, OwnedRows, Principal, SharedAccess,
}
import dream_agent/error.{AgentError, agent_error_to_dream_error}
import dream_agent/history.{Derived, Original, Source, Sourced, Untraceable}
import dream_agent/identity.{RunId, SessionId}
import dream_agent/memory.{Everyone, Owner, Roles, Search}
import dream_agent/outcome.{HistoryDenied}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_oid, nil}
import gleam/erlang/process.{
  monitor, new_selector, new_subject, receive_forever, select_specific_monitor,
  selector_receive_forever, self, send, spawn_unlinked,
}
import gleam/function.{identity}
import gleam/option.{None}
import snippets/local_store.{close, collection, notes}

pub fn tests() -> TestSuite {
  describe("Local memory", [
    it("do not evaluate a search predicate over hidden records", fn() {
      // Arrange
      let data = collection(never_search, visible)
      let writer = SharedAccess(AllRows(person("alice", "red", "sales")), [])
      let member = AllRows(person("ben", "red", "review"))
      let stranger = AllRows(person("carol", "red", "operations"))
      let group = SharedAccess(member, [stranger])
      let store = notes(data, writer, tools)
      let assert Ok(Nil) =
        store.save("private", Roles(["review"]), Original(source(1)))
      let assert Ok(Nil) =
        store.save(
          "source denied",
          Everyone,
          Derived(source(2), [dependency()]),
        )
      // Act
      let found = store.find(Search("all"), group)
      let removed = store.forget(Search("all"), group)
      close(data)
      // Assert
      #(found, removed)
      |> should
      |> be_equal(#(Ok([]), Ok(0)))
      |> or_fail_with("Expected filtering before a search or mutation")
    }),
    it("stop a shared collection on owner exit", fn() {
      // Arrange
      let ready = new_subject()
      let worker = new_subject()
      let _ = spawn_unlinked(fn() { start_owner(ready, worker) })
      let #(store, stop) = receive_forever(ready)
      let access = SharedAccess(AllRows(person("alice", "red", "review")), [])
      let assert Ok(_) = store.find(Search("all"), access)
      let watch = monitor(receive_forever(worker))
      let selector = new_selector() |> select_specific_monitor(watch, identity)
      // Act
      send(stop, Nil)
      let _ = selector_receive_forever(selector)
      let actual = store.find(Search("all"), access)
      // Assert
      actual
      |> should
      |> be_equal(Error(create_denial("Memory collection unavailable")))
      |> or_fail_with("Expected collection shutdown after owner exit")
    }),
    it("authorize each reader before searching and removing values", fn() {
      // Arrange
      let data = collection(matches, visible)
      let writer = SharedAccess(AllRows(person("alice", "red", "sales")), [])
      let peer = AllRows(person("ben", "red", "review"))
      let shared =
        SharedAccess(peer, [AllRows(person("alice", "red", "sales"))])
      let store = notes(data, writer, tools)
      let first = Original(source(1))
      let second = Original(source(2))
      let assert Ok(Nil) =
        store.save("public", Roles(["sales", "review"]), first)
      let assert Ok(Nil) = store.save("private", Owner, second)
      // Act
      let before = store.find(Search("all"), shared)
      let count = store.forget(Search("all"), shared)
      let after = store.find(Search("all"), writer)
      let hidden = store.find(Search("private"), shared)
      close(data)
      // Assert
      #(before, count, after, hidden, store.tools())
      |> should
      |> be_equal(
        #(
          Ok([Sourced(first, "public")]),
          Ok(1),
          Ok([Sourced(second, "private")]),
          Ok([]),
          [],
        ),
      )
      |> or_fail_with("Expected independent roles and an intact private row")
    }),
    it("honor ownership, source visibility and organization boundaries", fn() {
      // Arrange
      let data = collection(matches, visible)
      let writer = SharedAccess(AllRows(person("alice", "red", "sales")), [])
      let store = notes(data, writer, tools)
      let source = source(1)
      let original = Original(source)
      let assert Ok(Nil) = store.save("shared", Everyone, original)
      let assert Ok(Nil) =
        store.save("derived", Everyone, Derived(source, [dependency()]))
      let other = SharedAccess(OwnedRows(person("ben", "red", "sales")), [])
      let foreign = SharedAccess(AllRows(person("alice", "blue", "sales")), [])
      // Act
      let local = store.find(Search("all"), writer)
      let own = store.find(Search("all"), other)
      let cross = store.find(Search("all"), foreign)
      let absent = store.find(Search("none"), writer)
      close(data)
      // Assert
      #(local, own, cross, absent)
      |> should
      |> be_equal(#(Ok([Sourced(original, "shared")]), Ok([]), Ok([]), Ok([])))
      |> or_fail_with("Expected every source to remain visible")
    }),
    it("reject unverifiable origins, denied readers and closed stores", fn() {
      // Arrange
      let data = collection(matches, visible)
      let writer = SharedAccess(AllRows(person("alice", "red", "sales")), [])
      let store = notes(data, writer, tools)
      // Act
      let missing = store.save("hidden", Everyone, Untraceable)
      let invalid =
        store.save("hidden", Everyone, Derived(source(1), [source(1)]))
      let blocked = store.forget(Search("all"), NoAudience("denied"))
      close(data)
      let stopped = store.find(Search("all"), writer)
      // Assert
      #(missing, invalid, blocked, stopped)
      |> should
      |> be_equal(#(
        Error(create_denial("Unverified memory origin")),
        Error(create_denial("Invalid memory source")),
        Error(create_denial("denied")),
        Error(create_denial("Memory collection unavailable")),
      ))
      |> or_fail_with("Expected explicit denials")
    }),
  ])
}

fn tools() {
  []
}

fn person(id, organization, role) {
  Actor(ForPerson(Principal(id, organization, [role])), [])
}

fn matches(search, value) {
  search == Search("all") || search == Search(value)
}

fn visible(source, _) {
  source != dependency()
}

fn dependency() {
  source(3)
}

fn source(index) {
  Source("red", SessionId(nil), RunId(max), index, namespace_oid)
}

fn create_denial(reason) {
  agent_error_to_dream_error(AgentError(None, None, HistoryDenied(reason)))
}

fn start_owner(ready, worker) {
  let stop = new_subject()
  let data =
    collection(fn(search, value) { observe(worker, search, value) }, visible)
  let access = SharedAccess(AllRows(person("alice", "red", "review")), [])
  let store = notes(data, access, tools)
  let assert Ok(Nil) = store.save("public", Everyone, Original(source(1)))
  send(ready, #(store, stop))
  receive_forever(stop)
}

fn observe(worker, search, value) {
  send(worker, self())
  matches(search, value)
}

fn never_search(_, _) {
  panic as "search reached hidden text"
}
