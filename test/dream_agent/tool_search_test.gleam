import dream_access.{
  Actor, AllRows, Allow, Deny, ForPerson, NoAudience, Principal, SharedAccess,
  allow, anyone, create_agent_ref, deny, permission, rules, through,
}
import dream_agent/access.{CallTool, create_tool_ref, get_tool, get_tool_ref}
import dream_agent/authorization.{ToolPolicy}
import dream_agent/history.{Original, Source}
import dream_agent/identity.{RunId, SessionId}
import dream_agent/memory.{Everyone, Owner, Search}
import dream_agent/store/in_memory.{
  create_in_memory_store, start_collection, stop_collection,
}
import dream_agent/tool.{Rejected, Returned, ToolFailure, run_tool, text_output}
import dream_agent/tool_test.{original_call}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_dns, namespace_url, nil}
import gleam/json.{string}
import gleam/option.{None}
import snippets/authorize_input.{authorize_input}
import snippets/echo_tool.{echo_tool}
import snippets/registered_tool.{register_tool}
import snippets/search_catalog.{catalog, discovery, matches}

pub fn tests() -> TestSuite {
  describe("Tool discovery", [
    it("check a discovered binding against current call rules", fn() {
      // Arrange
      let data = start_collection(matches: search, visible: visible)
      let store = create_in_memory_store(data, writer: writer(), tools: tools)
      let registered = register_tool(echo_tool(), nil)
      let index = catalog(store, [registered, register_tool(echo_tool(), max)])
      let assert Ok(Nil) = store.save(create_tool_ref(nil), Everyone, source(1))
      let assert Ok(Nil) = store.save(create_tool_ref(max), Owner, source(2))
      let assert Ok(Nil) =
        store.save(create_tool_ref(namespace_url), Everyone, source(3))
      let call = original_call()
      let operation = discovery(fn(_, _) { Ok(#(index, readers())) })
      // Act
      let result = run_tool(operation, call, "Hello", arguments: "\"greeting\"")
      let assert Ok([found]) = matches(index, "greeting", readers())
      let policy = ToolPolicy("company", None, load, revise, [])
      let denied = authorize_input(found, policy, False, call, string("Lee"))
      let accepted = authorize_input(found, policy, True, call, string("Lee"))
      let assert Ok(Allow) = accepted.result
      let reply = run_tool(get_tool(found), call, "Hello", arguments: "\"Lee\"")
      stop_collection(data)
      // Assert
      #(result, get_tool_ref(found), denied.result, reply)
      |> should
      |> be_equal(#(
        Ok(
          Returned(text_output(
            "[{\"name\":\"greet\",\"description\":\"Greet a person\"}]",
          )),
        ),
        create_tool_ref(nil),
        Ok(Deny("An explicit deny rule applies.")),
        Ok(Returned(text_output("Hello Lee"))),
      ))
      |> or_fail_with(
        "Expected the stable match to require a separate allow decision",
      )
    }),
    it("distinguish an empty result from a failed or disallowed lookup", fn() {
      // Arrange
      let data = start_collection(matches: search, visible: visible)
      let store = create_in_memory_store(data, writer: writer(), tools: tools)
      let index = catalog(store, [register_tool(echo_tool(), nil)])
      let operation = discovery(fn(_, _) { Ok(#(index, readers())) })
      let denied = discovery(fn(_, _) { Ok(#(index, NoAudience("sensitive"))) })
      let failed = Ok(Rejected(ToolFailure("Tool search unavailable")))
      // Act
      let empty =
        run_tool(operation, original_call(), "Hello", arguments: "\"none\"")
      let blocked =
        run_tool(denied, original_call(), "Hello", arguments: "\"greeting\"")
      stop_collection(data)
      let missing =
        run_tool(operation, original_call(), "Hello", arguments: "\"greeting\"")
      // Assert
      #(empty, blocked, missing)
      |> should
      |> be_equal(#(Ok(Returned(text_output("[]"))), failed, failed))
      |> or_fail_with("Expected an empty array and two redacted failures")
    }),
  ])
}

fn writer() {
  SharedAccess(
    AllRows(Actor(ForPerson(Principal("writer", "company", [])), [])),
    [],
  )
}

fn readers() {
  SharedAccess(AllRows(original_call().actor), [])
}

fn search(query, _) {
  query == Search("greeting")
}

fn tools() {
  []
}

fn visible(_, _) {
  True
}

fn source(i) {
  Original(Source("company", SessionId(nil), RunId(max), i, namespace_url))
}

fn load(_, permitted) {
  let entry = permission(CallTool(create_tool_ref(nil)))
  case permitted {
    True ->
      Ok(
        rules()
        |> allow(anyone(), to: entry)
        |> allow(through(anyone(), create_agent_ref(namespace_dns)), to: entry),
      )
    False -> Ok(rules() |> deny(anyone(), to: entry))
  }
}

fn revise(_, _, _) {
  panic as "no rewrite"
}
