import dream_agent/history.{Original, Source}
import dream_agent/identity.{RunId, SessionId}
import dream_agent/memory.{Owner, Store}
import dream_agent/provider.{MemoryToolDefinition}
import dream_agent/store/file_types.{
  AnthropicListing, Create, CustomListing, Delete, Deleted, ExpiresAt, File,
  FromLine, Insert, Lines, Moved, NoExpiry, Observed, Rename, Replace, Saved,
  Snapshot, View, WholeFile,
}
import dream_agent/store/files.{create_file_store}
import dream_agent/tool.{
  Rejected, Returned, ToolFailure, get_definition, run_tool, text_output,
}
import dream_agent/tool_test.{original_call}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_oid, nil}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/json.{string, to_string}
import gleam/list.{all}
import gleam/option.{None, Some}
import gleam/result.{try}
import gleam/time/timestamp.{from_unix_seconds}
import snippets/file_memory.{files}

pub fn tests() -> TestSuite {
  describe("Scoped memory file commands", [
    it("bind the provider type and validate typed saves", fn() {
      // Arrange
      let source =
        Original(Source("red", SessionId(nil), RunId(max), 1, namespace_oid))
      let assert Some(store) = files(rows(), transact, 2)
      let assert [tool] = store.tools()
      // Act
      let assert Ok(MemoryToolDefinition(name, _, _)) = get_definition(tool)
      let assert None = files(rows(), transact, 0)
      let assert None = files(rows(), transact, -1)
      let assert Error(_) =
        store.save(File("/memories/../other", "", NoExpiry), Owner, source)
      let assert Error(_) =
        store.save(File("/memories/x", "éx", NoExpiry), Owner, source)
      let actual = store.save(File("/memories/x", "é", NoExpiry), Owner, source)
      // Assert
      #(name, actual)
      |> should
      |> be_equal(#("memory", Ok(Nil)))
      |> or_fail_with("Expected a scoped two-byte save")
    }),
    it("select visible entries by relative depth and directory boundary", fn() {
      // Arrange
      let now = from_unix_seconds(3)
      let data = [
        file("project/notes", "ok"),
        file("project/old/archive", "deep"),
        file("project/.secret", "hidden"),
        file("project/node_modules/a", "dep"),
        file("projectile/j", "sibling"),
        File("/memories/expired/n", "old", ExpiresAt(now)),
      ]
      let root = view("/memories", "")
      let project = view("/memories/project", "")
      // Act
      let observed = [
        run_view(root, data, AnthropicListing),
        run_view(project, data, AnthropicListing),
        run_view(project, data, CustomListing(fn(_) { True })),
      ]
      // Assert
      observed
      |> should
      |> be_equal([
        text_output(
          "project/\nproject/notes\nproject/old/\nprojectile/\nprojectile/j",
        ),
        text_output("notes\nold/\nold/archive"),
        text_output(
          ".secret\nnode_modules/\nnode_modules/a\nnotes\nold/\nold/archive",
        ),
      ])
      |> or_fail_with("Do not leak sibling, expired or excluded paths")
    }),
    it("keep original line numbers and translate the range sentinel", fn() {
      // Arrange
      let path = "/memories/x"
      let data = [file("x", "one\ntwo\nthree")]
      let header = "Here's the content of /memories/x with line numbers:\n"
      // Act
      let actual = [
        execute(view(path, ""), data, View(path, WholeFile)),
        execute(
          view(path, ",\"view_range\":[2,2]"),
          data,
          View(path, Lines(2, 2)),
        ),
        execute(
          view(path, ",\"view_range\":[2,-1]"),
          data,
          View(path, FromLine(2)),
        ),
      ]
      // Assert
      actual
      |> should
      |> be_equal([
        Observed(header <> "1\tone\n2\ttwo\n3\tthree"),
        Observed(header <> "2\ttwo"),
        Observed(header <> "2\ttwo\n3\tthree"),
      ])
      |> or_fail_with("Expected inclusive file lines")
    }),
    it("check the authorized operation and return only its atomic delta", fn() {
      // Arrange
      let a = "/memories/a"
      let b = "/memories/b"
      let data = [file("a", "ab\ncd")]
      // Act
      let changes = [
        execute(create(a, "é"), [], Create(a)),
        execute(edit("ab", ",\"new_str\":\"y\""), data, Replace(a)),
        execute(edit("ab", ""), data, Replace(a)),
        execute(insert("0"), data, Insert(a)),
        execute(insert("1"), data, Insert(a)),
        execute(move(), data, Rename(a, b)),
        execute(remove(), data, Delete(a)),
      ]
      // Assert
      changes
      |> should
      |> be_equal([
        saved("é"),
        saved("y\ncd"),
        saved("\ncd"),
        saved("x\nab\ncd"),
        saved("ab\nx\ncd"),
        Moved(a, b, [#(a, b)]),
        Deleted(a, [a]),
      ])
      |> or_fail_with("Preserve the selected expiry and scoped changes")
    }),
    it("reject traversal and malformed fields before storage", fn() {
      // Arrange
      let bad = [
        "/memories",
        "/memory/x",
        "/memories/",
        "/memories//x",
        "/memories/./x",
        "/memories/..",
        "/memories/a\\b",
        "/memories/%2e%2e/private",
        "/memories/%252e%252e/private",
        "/memories/%00",
        "/memories/%2fetc",
        "/memories/%zz",
      ]
      let invalid = [
        insert("-1"),
        view("/memories", ",\"view_range\":[1,2]"),
        view("/memories/a", ",\"view_range\":[0,-1]"),
        view("/memories/a", ",\"view_range\":[3,2]"),
        view("/memories/a", ",\"file_text\":\"x\""),
        "{\"command\":\"rename\",\"old_path\":\"/memories/a\",\"new_path\":\"/other\"}",
      ]
      // Act
      let actual = #(
        all(bad, fn(path) { refused(create(path, "ok")) }),
        all(invalid, refused),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(True, True))
      |> or_fail_with("No rejected input should reach the transaction")
    }),
    it("move and delete only descendants with a complete path boundary", fn() {
      // Arrange
      let a = "/memories/a"
      let b = "/memories/b"
      let data = [
        file("a/c", "one"),
        file("a/d/e", "two"),
        file("aa/f", "neighbor"),
      ]
      // Act
      let actual = #(
        execute(move(), data, Rename(a, b)),
        execute(remove(), data, Delete(a)),
        rejected(
          "{\"command\":\"rename\",\"old_path\":\"/memories/a\",\"new_path\":\"/memories/a/new\"}",
          data,
          8,
        ),
      )
      // Assert
      actual
      |> should
      |> be_equal(#(
        Moved(a, b, [#(a <> "/c", b <> "/c"), #(a <> "/d/e", b <> "/d/e")]),
        Deleted(a, [a <> "/c", a <> "/d/e"]),
        True,
      ))
      |> or_fail_with(
        "Never rename a directory into itself or touch its neighbor",
      )
    }),
    it("insert a whole line even when the model omits a final newline", fn() {
      // Arrange
      let data = [file("a", "a\nb")]
      // Act
      let actual =
        execute(
          "{\"command\":\"insert\",\"path\":\"/memories/a\",\"insert_line\":1,\"insert_text\":\"x\"}",
          [file("a", "a\nb")],
          Insert("/memories/a"),
        )
      let last = execute(insert("2"), data, Insert("/memories/a"))
      // Assert
      #(actual, last)
      |> should
      |> be_equal(#(saved("a\nx\nb"), saved("a\nb\nx\n")))
      |> or_fail_with("Preserve line boundaries")
    }),
    it("reject invalid operations without leaking row contents", fn() {
      // Arrange
      let data = [
        file("a", "aaa"),
        file("b", "hidden"),
        file("d/f", "hidden"),
        File("/memories/c", "old", ExpiresAt(from_unix_seconds(3))),
      ]
      let commands = [
        create("/memories/a", ""),
        move(),
        edit("aa", ""),
        edit("", ""),
        edit("z", ""),
        insert("2"),
        view("/memories/c", ""),
        view("/memories/a", ",\"view_range\":[2,4]"),
        view("/memories/b", ",\"view_range\":[3,-1]"),
        view("/memories/unavailable", ""),
        view("/memories/d", ",\"view_range\":[1,1]"),
        create("/memories/d", "x"),
        create("/memories/b/d", "x"),
      ]
      // Act
      let actual = all(commands, fn(command) { rejected(command, data, 5) })
      let missing =
        all([edit("a", ""), move(), remove()], fn(command) {
          rejected(command, [], 5)
        })
      // Assert
      #(actual, missing)
      |> should
      |> be_equal(#(True, True))
      |> or_fail_with("Invalid commands must not commit")
    }),
    it("check the resulting UTF-8 bytes for every text operation", fn() {
      // Arrange
      let data = [file("a", "ab")]
      // Act
      let results = [
        rejected(create("/memories/b", "éx"), data, 2),
        rejected(edit("a", ",\"new_str\":\"é\""), data, 2),
        rejected(insert("0"), data, 2),
      ]
      // Assert
      results
      |> should
      |> be_equal([True, True, True])
      |> or_fail_with("Never truncate writes")
    }),
  ])
}

fn rows() {
  Store(fn(_, _) { panic }, fn(_, _, _) { Ok(Nil) }, fn(_, _) { panic }, fn() {
    panic
  })
}

fn file(name, text) {
  File("/memories/" <> name, text, NoExpiry)
}

fn saved(text) {
  Saved(File("/memories/a", text, ExpiresAt(from_unix_seconds(4))))
}

fn view(path, extra) {
  "{\"command\":\"view\",\"path\":" <> to_string(string(path)) <> extra <> "}"
}

fn create(path, text) {
  "{\"command\":\"create\",\"path\":"
  <> to_string(string(path))
  <> ",\"file_text\":"
  <> to_string(string(text))
  <> "}"
}

fn edit(old, extra) {
  "{\"command\":\"str_replace\",\"path\":\"/memories/a\",\"old_str\":\""
  <> old
  <> "\""
  <> extra
  <> "}"
}

fn insert(line) {
  "{\"command\":\"insert\",\"path\":\"/memories/a\",\"insert_line\":"
  <> line
  <> ",\"insert_text\":\"x\\n\"}"
}

fn move() {
  "{\"command\":\"rename\",\"old_path\":\"/memories/a\",\"new_path\":\"/memories/b\"}"
}

fn remove() {
  "{\"command\":\"delete\",\"path\":\"/memories/a\"}"
}

fn transact(call, services, operation, apply) {
  let #(data, expected, record) = services
  assert call == original_call()
  assert operation == expected
  use change <- try(apply(snapshot(data)))
  record(change)
  Ok(change)
}

fn snapshot(data) {
  Snapshot(data, from_unix_seconds(3), ExpiresAt(from_unix_seconds(4)))
}

fn run_view(raw, data, listing) {
  let assert Some(store) =
    create_file_store(
      rows(),
      fn(_, data, _, apply) { apply(snapshot(data)) },
      8,
      listing,
    )
  let assert [tool] = store.tools()
  let assert Ok(Returned(output)) = run_tool(tool, original_call(), data, raw)
  output
}

fn execute(raw, data, expected) {
  let subject = new_subject()
  let assert Some(store) = files(rows(), transact, 8)
  let assert [tool] = store.tools()
  let assert Ok(Returned(_)) =
    run_tool(tool, original_call(), #(data, expected, send(subject, _)), raw)
  receive_forever(subject)
}

fn refused(raw) {
  let assert Some(store) = files(rows(), fn(_, _, _, _) { panic }, 8)
  let assert [tool] = store.tools()
  let assert Ok(Rejected(ToolFailure(_))) =
    run_tool(tool, original_call(), Nil, raw)
  True
}

fn rejected(raw, data, cap) {
  let assert Some(store) =
    files(rows(), fn(_, data, _, apply) { apply(snapshot(data)) }, cap)
  let assert [tool] = store.tools()
  let assert Ok(Rejected(ToolFailure(_))) =
    run_tool(tool, original_call(), data, raw)
  True
}
