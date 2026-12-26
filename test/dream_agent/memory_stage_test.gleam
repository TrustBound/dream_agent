import dream_access.{
  Actor, AllRows, ForPerson, NoAudience, Principal, SharedAccess,
  create_agent_ref,
}
import dream_agent/agent.{create_binding, get_agent_ref}
import dream_agent/config.{
  Codec, Definition, Pin, add_agent, create_config, find_active_pin,
  validate_config,
}
import dream_agent/history.{Original, Source, Sourced}
import dream_agent/identity.{DefinitionVersion, RunId, SessionId}
import dream_agent/memory.{Owner, Search}
import dream_agent/memory_stage.{Journal, Receipt, create_bulk_line, find}
import dream_agent/turn.{NeedStage, create_state, get_plan, get_request_input}
import dream_agent/workflow.{StepKey}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_oid, nil}
import gleam/dynamic/decode.{list, string as decode_string}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/json.{array, string}
import gleam/option.{None, Some}
import gleam/result.{is_error}
import snippets/local_store.{close, collection, notes as open_notes}
import snippets/memory_lines.{binding, copy_notes, execute, save_note}
import snippets/run_store.{stage_store}
import snippets/typed_memory.{notes}

pub fn tests() -> TestSuite {
  describe("Journaled memory", [
    it("isolate reads and removal across runs of the same workflow", fn() {
      // Arrange
      let data = collection(matches, visible)
      let original = key("first")
      let resumed = key("second")
      let other = StepKey(..resumed, run: RunId(max))
      let bound = new_subject()
      let factory = fn(run) {
        send(bound, run)
        tools()
      }
      let first = stage_store(data, original, owner(), factory)
      let same = stage_store(data, resumed, owner(), factory)
      let separate = stage_store(data, other, owner(), factory)
      let global = open_notes(data, owner(), tools)
      let save = save_note(notes(first), create_agent_ref(max), single())
      let search =
        find(
          notes(same),
          reference: create_agent_ref(nil),
          definition: lookup(),
        )
      let journal = Journal(fresh, record)
      let assert Ok(_) =
        execute(save, original, "one", [source(1)], owner(), journal)
      let assert Ok(Nil) = separate.save("other", Owner, source(1))
      // Act
      let restored = execute(search, resumed, "query", [], owner(), journal)
      let isolated = separate.find(Search("query"), owner())
      let unscoped = global.find(Search("query"), owner())
      let removed = separate.forget(Search("query"), owner())
      let retained = first.find(Search("query"), owner())
      let _ = same.tools()
      close(data)
      // Assert
      #(restored, isolated, unscoped, removed, retained, receive_forever(bound))
      |> should
      |> be_equal(#(
        Ok(#(["one"], [source(1)])),
        Ok([Sourced(source(1), "other")]),
        Ok([]),
        Ok(1),
        Ok([Sourced(source(1), "one")]),
        original.run,
      ))
      |> or_fail_with("Expected the partition to precede matching and removal")
    }),
    it(
      "register search and save stages together under distinct references",
      fn() {
        // Arrange
        let data = collection(matches, visible)
        let memory = notes(open_notes(data, owner(), tools))
        let left = create_agent_ref(nil)
        let right = create_agent_ref(max)
        let search = find(memory, reference: left, definition: lookup())
        let save =
          create_bulk_line(memory, reference: right, definition: many())
        let root = copy_notes(memory, memory, left, right, lookup(), many())
        let parent =
          create_binding(root, reference: create_agent_ref(namespace_oid))
        let config =
          create_config()
          |> add_agent(binding(search), definition: lookup())
          |> add_agent(binding(save), definition: many())
          |> add_agent(parent, definition: lookup())
        // Act
        let result = validate_config(config)
        close(data)
        let assert Ok(registry) = result
        // Assert
        #(find_active_pin(left, registry), find_active_pin(right, registry))
        |> should
        |> be_equal(#(
          Ok(Pin(left, lookup().version)),
          Ok(Pin(right, many().version)),
        ))
        |> or_fail_with("Expected both memory stages to remain selectable")
      },
    ),
    it("pass sourced search results into an owner-only bulk save", fn() {
      // Arrange
      let data = collection(matches, visible)
      let target = collection(matches, visible)
      let input = open_notes(data, owner(), tools)
      let output = open_notes(target, owner(), tools)
      let assert Ok(Nil) = input.save("one", Owner, source(1))
      let assert Ok(Nil) = input.save("two", Owner, source(2))
      let search =
        find(
          notes(input),
          reference: create_agent_ref(nil),
          definition: lookup(),
        )
      let bulk =
        create_bulk_line(
          notes(output),
          reference: create_agent_ref(max),
          definition: many(),
        )
      let pipeline =
        copy_notes(
          notes(input),
          notes(output),
          create_agent_ref(nil),
          create_agent_ref(max),
          lookup(),
          many(),
        )
      let initial = create_state(pipeline, input: "query", reference: "step")
      let journal = Journal(fresh, record)
      // Act
      let assert Ok(NeedStage(request)) = get_plan(initial)
      let assert Ok(#(rows, sources)) =
        execute(search, key("search"), "query", [], owner(), journal)
      let result = execute(bulk, key("bulk"), rows, sources, owner(), journal)
      let visible = output.find(Search("query"), owner())
      let hidden = output.find(Search("query"), reader("visitor"))
      close(data)
      close(target)
      // Assert
      #(
        get_request_input(request).key,
        get_agent_ref(binding(search)),
        result,
        visible,
        hidden,
      )
      |> should
      |> be_equal(#(
        "1",
        create_agent_ref(nil),
        Ok(#(["one", "two"], [source(1), source(2)])),
        Ok([Sourced(source(1), "one"), Sourced(source(2), "two")]),
        Ok([]),
      ))
      |> or_fail_with(
        "Expected typed values and their ordered source identities",
      )
    }),
    it("restore an acknowledged save without calling the writer again", fn() {
      // Arrange
      let data = collection(matches, visible)
      let store = open_notes(data, owner(), tools)
      let item = save_note(notes(store), create_agent_ref(max), single())
      let receipts = new_subject()
      let journal =
        Journal(fresh, fn(receipt) {
          send(receipts, receipt)
          Ok(Nil)
        })
      let assert Ok(_) =
        execute(item, key("save"), "body", [source(1)], owner(), journal)
      let receipt = receive_forever(receipts)
      let assert Error(withdrawn) =
        store.find(Search("query"), NoAudience("Access withdrawn"))
      let replay =
        Journal(
          fn(_, readers) {
            case readers == owner() {
              True -> Ok(Some(receipt))
              False -> Error(withdrawn)
            }
          },
          unexpected,
        )
      // Act
      let assert Error(_) =
        execute(item, key("save"), "body", [source(1)], reader("other"), replay)
      let restored =
        execute(item, key("save"), "body", [source(1)], owner(), replay)
      let changed =
        execute(item, key("save"), "new", [source(1)], owner(), replay)
      let altered = Receipt(..receipt, origins: [source(2)])
      let bad =
        execute(
          item,
          key("save"),
          "body",
          [source(1)],
          owner(),
          Journal(fn(_, _) { Ok(Some(altered)) }, unexpected),
        )
      let persisted = store.find(Search("query"), owner())
      close(data)
      // Assert
      #(restored, is_error(changed), is_error(bad), persisted)
      |> should
      |> be_equal(#(
        Ok(#("body", [source(1)])),
        True,
        True,
        Ok([Sourced(source(1), "body")]),
      ))
      |> or_fail_with(
        "Expected one committed write and rejection of changed inputs",
      )
    }),
    it("stop before recording denied or incorrectly sourced work", fn() {
      // Arrange
      let data = collection(matches, visible)
      let store = open_notes(data, NoAudience("write denied"), tools)
      let item = save_note(notes(store), create_agent_ref(max), single())
      let search =
        find(
          notes(store),
          reference: create_agent_ref(nil),
          definition: lookup(),
        )
      let journal = Journal(fresh, unexpected)
      let wrong = StepKey(..key("save"), organization: "foreign")
      // Act
      let denied =
        execute(item, key("save"), "value", [source(1)], owner(), journal)
      let missing = execute(item, key("save"), "value", [], owner(), journal)
      let foreign = execute(item, wrong, "value", [source(1)], owner(), journal)
      let fabricated =
        execute(search, key("lookup"), "value", [source(1)], owner(), journal)
      close(data)
      // Assert
      #(
        is_error(denied),
        is_error(missing),
        is_error(foreign),
        is_error(fabricated),
      )
      |> should
      |> be_equal(#(True, True, True, True))
      |> or_fail_with("Expected no completed receipt")
    }),
  ])
}

fn owner() {
  reader("owner")
}

fn reader(id) {
  SharedAccess(AllRows(Actor(ForPerson(Principal(id, "red", [])), [])), [])
}

fn key(name) {
  StepKey(
    "red",
    RunId(nil),
    Pin(create_agent_ref(max), DefinitionVersion("parent")),
    name,
  )
}

fn source(index) {
  Original(Source("red", SessionId(nil), RunId(max), index, namespace_oid))
}

fn matches(_, _) {
  True
}

fn visible(_, _) {
  True
}

fn tools() {
  []
}

fn fresh(_, _) {
  Ok(None)
}

fn record(_) {
  Ok(Nil)
}

fn unexpected(_) {
  panic as "unexpected receipt"
}

fn text() {
  Codec(string, decode_string)
}

fn texts() {
  Codec(strings, list(decode_string))
}

fn strings(values) {
  array(values, string)
}

fn single() {
  Definition(DefinitionVersion("v1"), text(), text())
}

fn lookup() {
  Definition(DefinitionVersion("v1"), text(), texts())
}

fn many() {
  Definition(DefinitionVersion("v1"), texts(), texts())
}
