import dream_access.{
  Actor, AllRows, ForPerson, NoAudience, OwnedRows, Principal, SharedAccess,
}
import dream_agent/access.{ReaderColumns}
import dream_agent/history.{Original, Source, Sourced}
import dream_agent/identity.{RunId, SessionId}
import dream_agent/memory.{Roles, Search}
import dream_agent/store/postgres.{
  type Query, Available, Connection, Match, MissingVector, Plan, Query, Text,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_oid, nil}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/option.{None, Some}
import gleam/result.{is_error}
import snippets/postgres_notes.{initialize, inspect_matches}

pub fn tests() -> TestSuite {
  describe("PostgreSQL memory", [
    it("avoid setup when the extension is absent", fn() {
      // Arrange
      let absent =
        Connection(..connection(), available: unavailable, install: unexpected)
      // Act
      let result = initialize(absent)
      // Assert
      result
      |> should
      |> be_equal(Ok(MissingVector))
      |> or_fail_with("Expected an explicit missing capability")
    }),
    it("bind all readers in one query and preserve original metadata", fn() {
      // Arrange
      let events = new_subject()
      let database =
        Connection(
          ..connection(),
          install: fn() {
            send(events, None)
            Ok(Nil)
          },
          query: fn(query) {
            send(events, Some(query))
            Ok([row()])
          },
        )
      let assert Ok(Available(store)) = initialize(database)
      let expected =
        Query(
          Search("policy"),
          [
            ReaderColumns("red", Some("lee"), ["sales"], True),
            ReaderColumns("red", Some("pat"), ["review"], False),
          ],
          plan(),
        )
      // Act
      let found = inspect_matches("policy", readers(), database)
      let records = store.find(Search("policy"), readers())
      let removed = store.forget(Search("policy"), readers())
      // Assert
      #(
        found,
        records,
        removed,
        receive_forever(events),
        receive_forever(events),
        receive_forever(events),
      )
      |> should
      |> be_equal(#(
        Ok([row()]),
        Ok([row().item]),
        Ok(1),
        None,
        Some(expected),
        Some(expected),
      ))
      |> or_fail_with(
        "Expected one projection for each lookup and a scoped removal",
      )
    }),
    it("reject missing or mixed authority before planning search", fn() {
      // Arrange
      let blocked = Connection(..connection(), plan: forbidden)
      let foreign =
        SharedAccess(AllRows(actor("lee", "red", "sales")), [
          AllRows(actor("pat", "blue", "review")),
        ])
      // Act
      let absent = inspect_matches("policy", NoAudience("denied"), blocked)
      let mixed = inspect_matches("policy", foreign, blocked)
      // Assert
      #(is_error(absent), is_error(mixed))
      |> should
      |> be_equal(#(True, True))
      |> or_fail_with("Expected denial before the embedding operation")
    }),
  ])
}

fn connection() {
  Connection(available, install, prepare, lookup, save, remove, tools)
}

fn available() {
  Ok(True)
}

fn unavailable() {
  Ok(False)
}

fn install() {
  Ok(Nil)
}

fn unexpected() {
  panic as "installed without pgvector"
}

fn forbidden(_, _) {
  panic as "planned a denied query"
}

fn prepare(_, _) {
  Ok(plan())
}

fn plan() {
  Plan(nil, [namespace_oid], max, Text("simple"))
}

fn lookup(_) {
  Ok([row()])
}

fn save(_, _, _) {
  Ok(Nil)
}

fn remove(query: Query) {
  let assert Query(_, [_, _], _) = query
  Ok(1)
}

fn tools() {
  []
}

fn row() {
  let source = Source("red", SessionId(nil), RunId(max), 1, namespace_oid)
  Match(
    Sourced(Original(source), "policy"),
    Roles(["sales", "review"]),
    Some("lee"),
  )
}

fn readers() {
  SharedAccess(OwnedRows(actor("lee", "red", "sales")), [
    AllRows(actor("pat", "red", "review")),
  ])
}

fn actor(id, org, role) {
  Actor(ForPerson(Principal(id, org, [role])), [])
}
