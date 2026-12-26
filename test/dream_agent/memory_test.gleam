import dream_agent/history.{Original, Source}
import dream_agent/identity.{RunId, SessionId}
import dream_agent/memory.{
  type Store, Owner, Roles, Store, item_to_text, memory, parse_item, save_item,
  serialize_item, set_audience, set_store,
}
import dream_agent/schema.{integer_schema, parse_input, string_schema}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_oid, nil}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/int.{to_string}
import gleam/json.{int}
import snippets/typed_memory.{notes, preview, record, round_trip}

pub fn tests() -> TestSuite {
  describe("Typed collection", [
    it("round trip multilingual text and JSON delimiters", fn() {
      // Arrange
      let collection = notes(store(unexpected))
      let value = "費用 \"Café\"\n☕"
      // Act
      let actual = round_trip(collection, value)
      // Assert
      actual
      |> should
      |> be_equal(Ok(value))
      |> or_fail_with("Expected exact text after decoding")
    }),
    it("reject the wrong stored representation", fn() {
      // Arrange
      let collection = notes(store(unexpected))
      // Act
      let actual = parse_item(collection, "34")
      // Assert
      actual
      |> should
      |> be_equal(parse_input("34", using: string_schema()))
      |> or_fail_with("Expected the string schema to reject a number")
    }),
    it("send the exact owner audience and source to the store", fn() {
      // Arrange
      let events = new_subject()
      let collection =
        notes(
          store(fn(item, readers, origin) {
            {
              send(events, #(item, readers, origin))
              Ok(Nil)
            }
          }),
        )
      // Act
      let assert Ok(Nil) = record(collection, "résumé", source())
      let actual = receive_forever(events)
      // Assert
      actual
      |> should
      |> be_equal(#("résumé", Owner, source()))
      |> or_fail_with("Expected the audience and source on the saved item")
    }),
    it("send each item with its own evaluated audience", fn() {
      // Arrange
      let events = new_subject()
      let capture = fn(item, readers, origin) {
        {
          send(events, #(item, readers, origin))
          Ok(Nil)
        }
      }
      let collection = counts(store(capture))
      // Act
      let assert Ok(Nil) = save_item(collection, 1, origin: source())
      let assert Ok(Nil) = save_item(collection, 2, origin: source())
      let actual = #(receive_forever(events), receive_forever(events))
      // Assert
      actual
      |> should
      |> be_equal(#(#(1, Roles(["review"]), source()), #(2, Owner, source())))
      |> or_fail_with("Expected the selected audience for each count")
    }),
    it("keep model descriptions distinct from stored values", fn() {
      // Arrange
      let collection = counts(store(unexpected))
      // Act
      let actual = #(
        serialize_item(collection, 7),
        item_to_text(collection, 7),
        preview(notes(store(unexpected)), "hello"),
      )
      // Assert
      actual
      |> should
      |> be_equal(#("7", "count 7", "hello"))
      |> or_fail_with("Expected only the typed value in storage")
    }),
  ])
}

fn source() {
  Original(Source("red", SessionId(nil), RunId(max), 1, namespace_oid))
}

fn counts(store: Store(Nil, Int)) {
  memory(
    name: "counts",
    schema: integer_schema(),
    to_json: int,
    describe: fn(value) { "count " <> to_string(value) },
  )
  |> set_store(store)
  |> set_audience(select)
}

fn select(item) {
  case item {
    1 -> Roles(["review"])
    _ -> Owner
  }
}

fn store(save) {
  Store(
    fn(_, _) { panic as "unexpected read" },
    save,
    fn(_, _) { panic as "unexpected deletion" },
    fn() { panic as "unexpected tool use" },
  )
}

fn unexpected(_, _, _) {
  panic as "unexpected save"
}
