//// Check correlation through the public transport, decision and question APIs.

import dream_access.{Actor, ForPerson, Principal}
import dream_agent/access.{ServerRef, create_tool_ref}
import dream_agent/action.{ActionRef, ActionRevision, AttemptId}
import dream_agent/decision.{Decision, DecisionVersion, ReviewedAction}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  InputChanged, InputPending, InputUnsupported, InvalidEnvelope, InvalidPacket,
  ReusedRequest,
}
import dream_agent/identity.{DecisionId, IntegerId, RunId}
import dream_agent/mcp.{
  type Pending, type ToolCall, Discovery, Matched, ToolCall, load_tool_revision,
}
import dream_agent/mcp_input.{
  type Exchange, type InputPolicy, type InputSnapshot, Dismissed, InputBinding,
  InputJournal, InputKey, InputPolicy, InputRecord, InputSnapshot, NeedsInput,
  Submitted, ToolReply,
}
import dream_agent/outcome.{HistoryDenied, McpFailed}
import dream_agent/question.{
  ChoiceAnswer, Declined, FormAnswer, FormQuestion, OpenUrlQuestion, UrlOpened,
  create_form_question, get_form_definition, validate_answer,
}
import dream_agent/schema.{build_schema, field, string_schema}
import dream_agent/tool.{ToolCall as Invocation}
import dream_errors.{type Error, get_cause}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_dns, namespace_oid, namespace_url, nil}
import gleam/dict.{delete, from_list, get, insert, new}
import gleam/dynamic/decode.{dict, dynamic, string, success}
import gleam/erlang/process.{
  demonitor_process, new_subject, receive_forever, selector_receive_forever,
  send,
}
import gleam/json.{object, parse, string as text, to_string}
import gleam/option.{None, Some}
import snippets/answer_input.{answer_peer, continue_tool}
import snippets/mcp_discovery.{probe_server}
import snippets/mcp_post.{read_document}
import snippets/mcp_transport.{accept_document, close_transport, open_transport}
import snippets/open_input.{ask_peer, open_questions}

const url = "https://identity.example.com/signin?client=preview"

const link =
  "{\"method\":\"elicitation/create\",\"params\":{\"mode\":\"url\",\"message\":\"Sign in\",\"url\":\"https://identity.example.com/signin?client=preview\"}}"

const opaque_state = "Ab+c/=  0007"

pub fn tests() -> TestSuite {
  describe("MCP input decisions", [
    it(
      "check current URL support before disclosing answers on a new connection",
      fn() {
        // Arrange
        let snapshot = saved()
        let modes = object([#("form", object([]))])
        // Act
        let actual = attempt_with_modes(snapshot, tool(9), modes)
        // Assert
        actual
        |> should
        |> be_equal(Error(cause(InputUnsupported)))
        |> or_fail_with("Expected to require URL support on the new connection")
      },
    ),
    it("open a form and a URL together with the exact original state", fn() {
      // Arrange
      let pending = request(input_reply(requests()))
      // Act
      let actual = inspect_request(pending)
      // Assert
      actual
      |> should
      |> be_equal(#(
        InputKey(binding(), IntegerId(8)),
        Some(opaque_state),
        "Who?",
        to_string(get_form_definition(form())),
        OpenUrlQuestion("Sign in", url),
      ))
      |> or_fail_with(
        "Expected to open a form and a URL together with the exact original state",
      )
    }),
    it(
      "resume on a fresh connection with all original arguments and both committed answers",
      fn() {
        // Arrange
        let snapshot = saved()
        // Act
        let actual = resume(snapshot)
        // Assert
        actual
        |> should
        |> be_equal(expected(
          "\"requestState\":\"Ab+c/=  0007\",\"inputResponses\":{\"person\":{\"action\":\"accept\",\"content\":{\"name\":\"Lee\"}},\"login\":{\"action\":\"accept\"}}",
        ))
        |> or_fail_with(
          "Expected to resume on a fresh connection with all original arguments and both committed answers",
        )
      },
    ),
    it("distinguish refusal and dismissal without fabricating state", fn() {
      // Arrange
      let original = saved()
      let without_state = InputRecord(..original.record, state: None)
      let replies =
        from_list([
          #("person", ticket(nil, Submitted(Declined))),
          #("login", ticket(max, Dismissed)),
        ])
      // Act
      let actual =
        resume(InputSnapshot(..original, record: without_state, replies:))
      // Assert
      actual
      |> should
      |> be_equal(expected(
        "\"inputResponses\":{\"person\":{\"action\":\"decline\"},\"login\":{\"action\":\"cancel\"}}",
      ))
      |> or_fail_with(
        "Expected to distinguish refusal and dismissal without fabricating state",
      )
    }),
    it("resume a state-only exchange without adding responses", fn() {
      // Arrange
      let #(_, record, _) =
        open_record(request(
          "{\"resultType\":\"input_required\",\"requestState\":\"\"}",
        ))
      // Act
      let actual = resume(InputSnapshot(record, new(), new()))
      // Assert
      actual
      |> should
      |> be_equal(expected("\"requestState\":\"\""))
      |> or_fail_with(
        "Expected to resume a state-only exchange without adding responses",
      )
    }),
    it("save checked form content with the reviewed key and version", fn() {
      // Arrange
      let snapshot = InputSnapshot(..saved(), replies: new())
      let events = new_subject()
      let journal =
        InputJournal(..store(snapshot), save: fn(saved, input, reply) {
          send(events, #(saved, input, reply))
          Ok(Nil)
        })
      // Act
      let actual = answer_and_read(snapshot, journal, events)
      // Assert
      actual
      |> should
      |> be_equal(#(snapshot, "person", ticket(nil, account())))
      |> or_fail_with(
        "Expected to save checked form content with the reviewed key and version",
      )
    }),
    it("reject a stale decision version before persisting an answer", fn() {
      // Arrange
      let stale =
        Decision(..ticket(nil, account()), version: DecisionVersion(max))
      // Act
      let actual = submit(saved(), "person", stale)
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InputChanged)))
      |> or_fail_with(
        "Expected to reject a stale decision version before persisting an answer",
      )
    }),
    it("reject a response from another decision", fn() {
      // Arrange
      let unrelated = ticket(max, account())
      // Act
      let actual = submit(saved(), "person", unrelated)
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InputChanged)))
      |> or_fail_with("Expected to reject a response from another decision")
    }),
    it("prevent selection data from becoming form content", fn() {
      // Arrange
      let answer = Submitted(ChoiceAnswer(["yes"], None))
      // Act
      let actual = submit(saved(), "person", ticket(nil, answer))
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InputUnsupported)))
      |> or_fail_with(
        "Expected to prevent selection data from becoming form content",
      )
    }),
    it("check the form reader before saving a response", fn() {
      // Arrange
      let reply = Submitted(FormAnswer(object([])))
      // Act
      let actual = submit(saved(), "person", ticket(nil, reply))
      // Assert
      actual
      |> should
      |> be_equal(invalid_form())
      |> or_fail_with(
        "Expected to check the form reader before saving a response",
      )
    }),
    it("withhold a partial answer set on recovery", fn() {
      // Arrange
      let snapshot =
        InputSnapshot(
          ..saved(),
          replies: from_list([#("person", ticket(nil, account()))]),
        )
      // Act
      let actual = attempt(snapshot, tool(9))
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InputPending)))
      |> or_fail_with("Expected to withhold a partial answer set on recovery")
    }),
    it("reject an unrelated response key even when the counts match", fn() {
      // Arrange
      let old = saved()
      let replies =
        old.replies
        |> delete("person")
        |> insert("elsewhere", ticket(nil, account()))
      // Act
      let actual = attempt(InputSnapshot(..old, replies:), tool(9))
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InputChanged)))
      |> or_fail_with(
        "Expected to reject an unrelated response key even when the counts match",
      )
    }),
    it("reject a shared decision ID for different questions", fn() {
      // Arrange
      let old = saved()
      let decisions = insert(old.decisions, "login", ticket(nil, Nil))
      // Act
      let actual = attempt(InputSnapshot(..old, decisions:), tool(9))
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InputChanged)))
      |> or_fail_with(
        "Expected to reject a shared decision ID for different questions",
      )
    }),
    it("refuse stale reply evidence on restart", fn() {
      // Arrange
      let old = saved()
      let decisions =
        insert(
          old.decisions,
          "person",
          Decision(..ticket(nil, Nil), version: DecisionVersion(max)),
        )
      // Act
      let actual = attempt(InputSnapshot(..old, decisions:), tool(9))
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InputChanged)))
      |> or_fail_with("Expected to refuse stale reply evidence on restart")
    }),
    it("reject a reply for a different action revision", fn() {
      // Arrange
      let old = saved()
      let wrong =
        Some(ReviewedAction(ActionRef(namespace_oid), ActionRevision(nil)))
      let decisions =
        insert(
          old.decisions,
          "person",
          Decision(..ticket(nil, Nil), action: wrong),
        )
      let replies =
        insert(
          old.replies,
          "person",
          Decision(..ticket(nil, account()), action: wrong),
        )
      // Act
      let actual = attempt(InputSnapshot(..old, decisions:, replies:), tool(9))
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InputChanged)))
      |> or_fail_with(
        "Expected to reject a reply for a different action revision",
      )
    }),
    it("reject an unrelated attempt returned by the journal", fn() {
      // Arrange
      let snapshot = saved()
      let command = Invocation(..binding().invocation, attempt: AttemptId(nil))
      let key =
        InputKey(InputBinding(..binding(), invocation: command), IntegerId(8))
      // Act
      let actual =
        answer_peer(
          key,
          store(snapshot),
          policy(),
          "person",
          ticket(nil, account()),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InputChanged)))
      |> or_fail_with(
        "Expected to reject an unrelated attempt returned by the journal",
      )
    }),
    it("reject a reused transport ID even on a fresh connection", fn() {
      // Arrange
      let snapshot = saved()
      // Act
      let actual = attempt(snapshot, tool(8))
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(ReusedRequest(IntegerId(8)))))
      |> or_fail_with(
        "Expected to reject a reused transport ID even on a fresh connection",
      )
    }),
    it("refuse substituted tool arguments on restart", fn() {
      // Arrange
      let changed =
        ToolCall(..tool(9), arguments: from_list([#("query", text("Boston"))]))
      // Act
      let actual = attempt(saved(), changed)
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InputChanged)))
      |> or_fail_with(
        "Expected to refuse substituted tool arguments on restart",
      )
    }),
    it("refuse a different tool name on restart", fn() {
      // Arrange
      let changed = ToolCall(..tool(9), name: "update")
      // Act
      let actual = attempt(saved(), changed)
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InputChanged)))
      |> or_fail_with("Expected to refuse a different tool name on restart")
    }),
    it("recheck tool authority before claiming continuation", fn() {
      // Arrange
      let changed = ToolCall(..tool(9), authorize: fn(_, _) { Error(denied()) })
      // Act
      let actual = attempt(saved(), changed)
      // Assert
      actual
      |> should
      |> be_equal(Error(denied()))
      |> or_fail_with(
        "Expected to recheck tool authority before claiming continuation",
      )
    }),
    it(
      "propagate a refused dispatch claim without queueing a wire request",
      fn() {
        // Arrange
        let snapshot = saved()
        // Act
        let actual = refused(snapshot)
        // Assert
        actual
        |> should
        |> be_equal(Error(denied()))
        |> or_fail_with(
          "Expected to propagate a refused dispatch claim without queueing a wire request",
        )
      },
    ),
    it(
      "reject removed state and requests instead of fabricating empty answers",
      fn() {
        // Arrange
        let old = saved()
        let missing = InputRecord(..old.record, requests: None, state: None)
        // Act
        let actual = attempt(InputSnapshot(..old, record: missing), tool(9))
        // Assert
        actual
        |> should
        |> be_equal(Error(cause(InputChanged)))
        |> or_fail_with(
          "Expected to reject removed state and requests instead of fabricating empty answers",
        )
      },
    ),
    it("refuse a URL that was not negotiated", fn() {
      // Arrange
      let assert Ok(NeedsInput(pending)) =
        ask(input_reply(requests()), object([#("form", object([]))]))
      // Act
      let actual = open_questions(pending, empty_store(), policy())
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InputUnsupported)))
      |> or_fail_with("Expected to refuse a URL that was not negotiated")
    }),
    it("apply current destination policy without opening the URL", fn() {
      // Arrange
      let denied_url =
        InputPolicy(..policy(), url: fn(_, _, _) { Error(denied()) })
      // Act
      let actual =
        open_questions(
          request(input_reply(requests())),
          empty_store(),
          denied_url,
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(denied()))
      |> or_fail_with(
        "Expected to apply current destination policy without opening the URL",
      )
    }),
    it("reject a relative URL before opening any questions", fn() {
      // Arrange
      let pending =
        request(input_reply(
          "{\"question\":{\"method\":\"elicitation/create\",\"params\":{\"mode\":\"url\",\"url\":\"/relative\",\"message\":\"Review\"}}}",
        ))
      // Act
      let actual = open_questions(pending, empty_store(), policy())
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InvalidEnvelope)))
      |> or_fail_with(
        "Expected to reject a relative URL before opening any questions",
      )
    }),
    it("reject a form reader for a different schema", fn() {
      // Arrange
      let pending =
        request(input_reply(
          "{\"question\":{\"method\":\"elicitation/create\",\"params\":{\"requestedSchema\":{\"type\":\"object\",\"properties\":{}},\"message\":\"Review\"}}}",
        ))
      // Act
      let actual = open_questions(pending, empty_store(), policy())
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InputChanged)))
      |> or_fail_with("Expected to reject a form reader for a different schema")
    }),
    it("reject an unknown elicitation mode", fn() {
      // Arrange
      let pending =
        request(input_reply(
          "{\"question\":{\"method\":\"elicitation/create\",\"params\":{\"mode\":\"other\",\"message\":\"Review\"}}}",
        ))
      // Act
      let actual = open_questions(pending, empty_store(), policy())
      // Assert
      actual
      |> should
      |> be_equal(Error(cause(InputUnsupported)))
      |> or_fail_with("Expected to reject an unknown elicitation mode")
    }),
    it("keep a malformed response distinct from no input", fn() {
      // Arrange
      let document = "{\"resultType\":\"input_required\"}"
      // Act
      let actual = classify(ask(document, full_modes()))
      // Assert
      actual
      |> should
      |> be_equal("invalid")
      |> or_fail_with(
        "Expected to keep a malformed response distinct from no input",
      )
    }),
  ])
}

fn full_modes() {
  object([#("form", object([])), #("url", object([]))])
}

fn connect(modes) {
  let #(session, transport, wire) = open_transport("service")
  let client =
    Discovery(
      IntegerId(7),
      "2026-07-28",
      "Harness",
      "1.0",
      from_list([#("elicitation", modes)]),
    )
  let pending = probe_server(session, client)
  let _sent = receive_forever(wire)
  let assert Ok(Matched(IntegerId(7))) =
    accept_document(
      transport,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"resultType\":\"complete\",\"supportedVersions\":[\"2026-07-28\"],\"capabilities\":{\"tools\":{}},\"ttlMs\":3000,\"cacheScope\":\"private\"}}",
    )
  let assert Ok(_) = receive_answer(pending)
  let assert Ok(revision) = load_tool_revision(session)
  #(revision, transport, wire)
}

fn receive_answer(pending: Pending) {
  let result = selector_receive_forever(pending.replies)
  demonitor_process(pending.watch)
  result
}

fn receive_result(exchange: Exchange) {
  let result = selector_receive_forever(exchange.replies)
  demonitor_process(exchange.watch)
  result
}

fn binding() {
  let actor = Actor(ForPerson(Principal("lee", "studio", [])), [])
  let invocation =
    Invocation(
      RunId(nil),
      "call",
      ActionRef(namespace_oid),
      ActionRevision(namespace_url),
      AttemptId(max),
      actor,
      None,
      "lead",
    )
  InputBinding(ServerRef(nil), create_tool_ref(max), invocation)
}

fn tool(id) -> ToolCall(String) {
  let schema = {
    use query <- field("query", string_schema(), "Search term")
    build_schema(query)
  }
  ToolCall(
    IntegerId(id),
    "lookup",
    from_list([#("query", text("York"))]),
    schema,
    fn(_, _) { Ok(Nil) },
  )
}

fn form() {
  let schema = {
    use name <- field("name", string_schema(), "Account name")
    build_schema(name)
  }
  let assert Ok(FormQuestion(_, form)) =
    create_form_question(schema, message: "Who?")
  form
}

fn policy() -> InputPolicy {
  InputPolicy(fn(_, _, _) { Ok(form()) }, fn(_, _, _) { Ok(Nil) })
}

fn form_request() {
  "{\"method\":\"elicitation/create\",\"params\":{\"message\":\"Who?\",\"requestedSchema\":"
  <> to_string(get_form_definition(form()))
  <> "}}"
}

fn requests() {
  "{\"person\":" <> form_request() <> ",\"login\":" <> link <> "}"
}

fn input_reply(inputs) {
  "{\"resultType\":\"input_required\",\"inputRequests\":"
  <> inputs
  <> ",\"requestState\":\"Ab+c/=  0007\"}"
}

fn ask(inputs, modes) {
  let #(revision, transport, wire) = connect(modes)
  let assert Ok(exchange) = ask_peer(revision, tool(8), binding())
  let _sent = receive_forever(wire)
  let assert Ok(Matched(IntegerId(8))) =
    accept_document(
      transport,
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":" <> inputs <> "}",
    )
  let reply = receive_result(exchange)
  close_transport(transport)
  reply
}

fn request(inputs) {
  let assert Ok(NeedsInput(request)) = ask(inputs, full_modes())
  request
}

fn denied() -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, HistoryDenied("revoked")))
}

fn cause(reason) {
  agent_error_to_dream_error(AgentError(
    None,
    None,
    McpFailed("service", reason),
  ))
}

fn empty_store() {
  InputJournal(
    fn(_, _) { panic as "Unexpected group creation" },
    fn(_) { panic as "Unexpected private read" },
    fn(_, _, _) { panic as "Unexpected decision save" },
    fn(_, _, _) { panic as "Unexpected dispatch admission" },
  )
}

fn open_record(request) {
  let events = new_subject()
  let store =
    InputJournal(..empty_store(), open: fn(record, questions) {
      send(events, #(record, questions))
      Ok(Nil)
    })
  let assert Ok(key) = open_questions(request, store, policy())
  let #(record, questions) = receive_forever(events)
  #(key, record, questions)
}

fn ticket(id, details) {
  let call = binding().invocation
  Decision(
    DecisionId(id),
    DecisionVersion(namespace_dns),
    "studio",
    None,
    Some(ReviewedAction(call.action_ref, call.revision)),
    details,
  )
}

fn account() {
  Submitted(FormAnswer(object([#("name", text("Lee"))])))
}

fn saved() {
  let #(_, record, _) = open_record(request(input_reply(requests())))
  InputSnapshot(
    record,
    from_list([#("person", ticket(nil, Nil)), #("login", ticket(max, Nil))]),
    from_list([
      #("person", ticket(nil, account())),
      #("login", ticket(max, Submitted(UrlOpened))),
    ]),
  )
}

fn store(snapshot: InputSnapshot) {
  InputJournal(..empty_store(), load: fn(_) { Ok(snapshot) })
}

fn submit(snapshot: InputSnapshot, key, reply) {
  answer_peer(snapshot.record.key, store(snapshot), policy(), key, reply)
}

fn attempt(snapshot: InputSnapshot, tool) {
  attempt_with_modes(snapshot, tool, full_modes())
}

fn attempt_with_modes(snapshot: InputSnapshot, tool, modes) {
  let #(revision, transport, _) = connect(modes)
  let result =
    continue_tool(
      snapshot.record.key,
      store(snapshot),
      policy(),
      revision,
      tool,
    )
  close_transport(transport)
  result
}

fn resume(snapshot: InputSnapshot) {
  let #(revision, transport, wire) = connect(full_modes())
  let journal =
    InputJournal(..store(snapshot), claim: fn(saved, current, id) {
      require_claim(#(snapshot, revision, IntegerId(9)), #(saved, current, id))
    })
  let assert Ok(pending) =
    continue_tool(snapshot.record.key, journal, policy(), revision, tool(9))
  let #(id, document) = read_document(receive_forever(wire))
  let assert Ok(Matched(IntegerId(9))) =
    accept_document(
      transport,
      "{\"jsonrpc\":\"2.0\",\"id\":9,\"result\":{\"resultType\":\"complete\"}}",
    )
  let assert Ok(ToolReply(_)) = receive_result(pending)
  close_transport(transport)
  let assert Ok(params) =
    parse(document, decode.field("params", dict(string, dynamic), success))
  #(id, delete(params, "_meta"))
}

fn require_claim(expected, actual) {
  case expected == actual {
    True -> Ok(Nil)
    False -> Error(denied())
  }
}

fn expected(fields) {
  let assert Ok(value) =
    parse(
      "{\"name\":\"lookup\",\"arguments\":{\"query\":\"York\"},"
        <> fields
        <> "}",
      dict(string, dynamic),
    )
  #(IntegerId(9), value)
}

fn inspect_request(pending) {
  let #(key, record, questions) = open_record(pending)
  let assert Ok(FormQuestion(message, form)) = get(questions, "person")
  let assert Ok(link) = get(questions, "login")
  #(key, record.state, message, to_string(get_form_definition(form)), link)
}

fn answer_and_read(snapshot: InputSnapshot, journal, events) {
  let assert Ok(Nil) =
    answer_peer(
      snapshot.record.key,
      journal,
      policy(),
      "person",
      ticket(nil, account()),
    )
  receive_forever(events)
}

fn invalid_form() {
  let assert Error(reason) =
    validate_answer(FormQuestion("Who?", form()), FormAnswer(object([])))
  Error(reason)
}

fn refused(snapshot: InputSnapshot) {
  let #(revision, transport, _) = connect(full_modes())
  let journal =
    InputJournal(..store(snapshot), claim: fn(_, _, _) { Error(denied()) })
  let result =
    continue_tool(snapshot.record.key, journal, policy(), revision, tool(9))
  close_transport(transport)
  result
}

fn classify(result: Result(value, Error(AgentError))) {
  let assert Error(reason) = result
  case get_cause(reason).reason {
    McpFailed("service", InvalidPacket(_)) -> "invalid"
    _ -> "other"
  }
}
