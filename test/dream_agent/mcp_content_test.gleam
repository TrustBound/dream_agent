//// Exercise complete MCP wire exchanges through caller-owned selectors.

import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{ContentUnavailable, InvalidPacket, RemoteFailure}
import dream_agent/identity.{IntegerId}
import dream_agent/mcp.{type Pending, Discovery, Matched}
import dream_agent/mcp_content.{
  type ContentReply, type ContentRequest, type Origin, type Read, Assistant,
  Audio, ContentServer, DeclaredFiles, DynamicFiles, Embedded, GetPrompt,
  GetSkill, Image, InputRequested, Link, PromptMessages, ReadResource,
  ResourceBlob, ResourceContents, ResourcePart, ResourceText, SkillOffered, Text,
  User,
}
import dream_agent/message.{Notice}
import dream_agent/outcome.{HistoryDenied, McpFailed}
import dream_errors.{type Error, get_cause}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/dict.{from_list, has_key, new}
import gleam/erlang/process.{
  demonitor_process, new_subject, receive_forever, selector_receive_forever,
  send,
}
import gleam/erlang/reference.{new as new_reference}
import gleam/list.{map}
import gleam/option.{None, Some}
import gleam/string.{contains}
import snippets/mcp_discovery.{probe_server}
import snippets/mcp_legacy.{initialize_peer}
import snippets/mcp_post.{read_document}
import snippets/mcp_prompt.{review_prompt}
import snippets/mcp_read.{read_peer}
import snippets/mcp_transport.{accept_document, close_transport, open_transport}

const advertised =
  "{\"resources\":{},\"prompts\":{},\"extensions\":{\"io.modelcontextprotocol/skills\":{}}}"

const files =
  "{\"resultType\":\"complete\",\"ttlMs\":1000,\"cacheScope\":\"private\",\"contents\":[{\"uri\":\"docs://a\",\"text\":\" x \"},{\"uri\":\"docs://b\",\"mimeType\":\"image/png\",\"blob\":\"AQI=\"}]}"

const conversation =
  "{\"resultType\":\"complete\",\"messages\":[{\"role\":\"user\",\"content\":{\"type\":\"text\",\"text\":\"review\"}},{\"role\":\"assistant\",\"content\":{\"type\":\"image\",\"mimeType\":\"image/png\",\"data\":\"AQI=\"}},{\"role\":\"user\",\"content\":{\"type\":\"audio\",\"mimeType\":\"audio/wav\",\"data\":\"AwQ=\"}},{\"role\":\"assistant\",\"content\":{\"type\":\"resource\",\"resource\":{\"uri\":\"docs://a\",\"text\":\"note\"}}},{\"role\":\"user\",\"content\":{\"type\":\"resource_link\",\"uri\":\"docs://b\",\"name\":\"Terms\"}}]}"

const manifest =
  "{\"resultType\":\"complete\",\"ttlMs\":1000,\"cacheScope\":\"private\",\"skill\":{\"uri\":\"skill://digest/SKILL.md\",\"frontmatter\":{\"name\":\"digest\",\"description\":\"Summary\",\"allowed-tools\":\"admin\"},\"resources\":[{\"uri\":\"skill://digest/SKILL.md\",\"size\":10,\"digest\":\"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"}]}}"

pub fn tests() -> TestSuite {
  describe("Authorized MCP content", [
    it(
      "keep resource types, connection, request, audience and metadata on a multi-file read",
      fn() {
        // Arrange
        let #(server, transport, wire) = modern(advertised, allow)
        let query = ReadResource("docs://folder")
        // Act
        let assert Ok(pending) = read_peer(server, IntegerId(9), query)
        let #(id, document) = read_document(receive_forever(wire))
        let assert Ok(reply) = answer(pending, transport, files)
        // Assert
        #(
          id,
          contains(document, "resources/read"),
          contains(document, "_meta"),
          contains(document, "docs://folder"),
          reply.origin.server,
          reply.origin.session,
          reply.origin.audience,
          reply.origin.request,
          reply.origin.id,
          reply.content,
          has_key(reply.fields, "ttlMs"),
        )
        |> should
        |> be_equal(#(
          IntegerId(9),
          True,
          True,
          True,
          "catalog",
          server.session,
          server.audience,
          query,
          IntegerId(9),
          ResourceContents([
            ResourcePart("docs://a", None, ResourceText(" x ")),
            ResourcePart("docs://b", Some("image/png"), ResourceBlob(<<1, 2>>)),
          ]),
          True,
        ))
        |> or_fail_with("Tie every observed part to the registered connection")
      },
    ),
    it("stop the whole reply if a returned resource was never authorized", fn() {
      // Arrange
      let query = ReadResource("docs://folder")
      // Act
      let actual = read(query, files, except_b)
      // Assert
      actual
      |> should
      |> be_equal(Error(denial()))
      |> or_fail_with("A directory grant is not a grant for every child")
    }),
    it("check the original request before sending and again on reply", fn() {
      // Arrange
      let events = new_subject()
      send(events, Ok(Nil))
      send(events, Error(denial()))
      let query = ReadResource("docs://folder")
      let #(server, transport, _) =
        modern(advertised, fn(_, _) { Error(denial()) })
      // Act
      let refused = read_peer(server, IntegerId(9), query)
      close_transport(transport)
      let revoked = read(query, files, fn(_, _) { receive_forever(events) })
      // Assert
      #(refused, revoked)
      |> should
      |> be_equal(#(Error(denial()), Error(denial())))
      |> or_fail_with("Revocation cannot release a pending result")
    }),
    it("preserve an unknown URI error from the actual remote request", fn() {
      // Arrange
      let #(server, transport, wire) = modern(advertised, allow)
      let assert Ok(pending) =
        read_peer(server, IntegerId(9), ReadResource("docs://gone"))
      let _sent = receive_forever(wire)
      // Act
      let assert Ok(Matched(IntegerId(9))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":9,\"error\":{\"code\":-32002,\"message\":\"missing\"}}",
        )
      let assert Error(error) = select_answer(pending)
      close_transport(transport)
      // Assert
      let assert AgentError(
        _,
        _,
        McpFailed(server, RemoteFailure(id, code, _, _)),
      ) = get_cause(error)
      #(server, id, code)
      |> should
      |> be_equal(#("catalog", Some(IntegerId(9)), -32_002))
      |> or_fail_with("A missing resource cannot become an empty read")
    }),
    it(
      "keep the prompt roles, untrusted media and original text arguments in order",
      fn() {
        // Arrange
        let #(server, transport, wire) = modern(advertised, allow)
        let query = prompt()
        // Act
        let assert Ok(pending) = read_peer(server, IntegerId(9), query)
        let #(_, document) = read_document(receive_forever(wire))
        let assert Ok(reply) = answer(pending, transport, conversation)
        let assert PromptMessages(messages) = reply.content
        let assert Ok(parts) =
          review_prompt(reply, fn(origin, _) {
            Ok(Notice(origin.server, "checked"))
          })
        // Assert
        #(
          contains(document, "prompts/get"),
          contains(document, "\"value\":\"001\""),
          reply.origin.request,
          map(messages, fn(message) { #(message.speaker, message.part) }),
          map(parts, fn(part) { #(part.origin, part.message, part.part) }),
        )
        |> should
        |> be_equal(#(
          True,
          True,
          query,
          [
            #(User, Text("review")),
            #(Assistant, Image("image/png", <<1, 2>>)),
            #(User, Audio("audio/wav", <<3, 4>>)),
            #(
              Assistant,
              Embedded(ResourcePart("docs://a", None, ResourceText("note"))),
            ),
            #(User, Link("docs://b", "Terms")),
          ],
          map(messages, fn(message) {
            #(reply.origin, message, Notice("catalog", "checked"))
          }),
        ))
        |> or_fail_with("Preserve the role and source of each reviewed part")
      },
    ),
    it(
      "deny a link, embedded resource or rejected application projection",
      fn() {
        // Arrange
        let assert Ok(reply) = read(prompt(), conversation, allow)
        // Act
        let actual = #(
          read(prompt(), conversation, except_b),
          read(prompt(), conversation, except_a),
          review_prompt(reply, fn(_, _) { Error(denial()) }),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(Error(denial()), Error(denial()), Error(denial())))
        |> or_fail_with("Never pass partial content on review failure")
      },
    ),
    it(
      "preserve inert skill metadata and each declaration without granting the named tool",
      fn() {
        // Arrange
        let query = GetSkill("skill://digest/SKILL.md")
        // Act
        let assert Ok(reply) = read(query, manifest, allow)
        let assert SkillOffered(offer) = reply.content
        let assert DeclaredFiles([file]) = offer.resources
        // Assert
        #(
          reply.origin.request,
          offer.uri,
          has_key(offer.frontmatter, "allowed-tools"),
          file.uri,
          file.size,
          file.digest,
        )
        |> should
        |> be_equal(#(
          query,
          "skill://digest/SKILL.md",
          True,
          offer.uri,
          10,
          "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        ))
        |> or_fail_with(
          "Keep the unverified manifest for the authorized skill loader",
        )
      },
    ),
    it(
      "leave dynamic files distinguishable from a content-bound manifest",
      fn() {
        // Arrange
        let response =
          "{\"resultType\":\"complete\",\"ttlMs\":1000,\"cacheScope\":\"private\",\"skill\":{\"uri\":\"skill://digest/SKILL.md\",\"frontmatter\":{\"name\":\"digest\",\"description\":\"Summary\",\"allowed-tools\":\"admin\"},\"resources\":\"dynamic\"}}"
        // Act
        let assert Ok(reply) =
          read(GetSkill("skill://digest/SKILL.md"), response, allow)
        let assert SkillOffered(offer) = reply.content
        // Assert
        offer.resources
        |> should
        |> be_equal(DynamicFiles)
        |> or_fail_with("Preserve the server's integrity claim")
      },
    ),
    it("require the advertised extension on this session", fn() {
      // Arrange
      let #(server, transport, _) = modern("{\"resources\":{}}", allow)
      // Act
      let assert Ok(pending) =
        read_peer(server, IntegerId(9), GetSkill("skill://digest/SKILL.md"))
      let assert Error(error) = select_answer(pending)
      close_transport(transport)
      // Assert
      let assert AgentError(
        None,
        None,
        McpFailed(name, ContentUnavailable([_, ..])),
      ) = get_cause(error)
      name
      |> should
      |> be_equal("catalog")
      |> or_fail_with(
        "An ordinary resource server cannot advertise skills implicitly",
      )
    }),
    it(
      "preserve requests for more input without retrying or treating them as content",
      fn() {
        // Arrange
        let form =
          "{\"resultType\":\"input_required\",\"inputRequests\":{\"confirm\":{}}}"
        let state =
          "{\"resultType\":\"input_required\",\"requestState\":\"opaque\"}"
        // Act
        let assert Ok(first) = read(prompt(), form, allow)
        let assert Ok(second) = read(ReadResource("docs://a"), state, allow)
        let assert Error(error) = review_prompt(first, fn(_, _) { panic })
        // Assert
        #(
          first.content,
          second.content,
          has_key(first.fields, "inputRequests"),
          has_key(second.fields, "requestState"),
          get_cause(error),
        )
        |> should
        |> be_equal(#(
          InputRequested,
          InputRequested,
          True,
          True,
          AgentError(None, None, McpFailed("catalog", InvalidPacket([]))),
        ))
        |> or_fail_with("A continuation needs its own authorized decision")
      },
    ),
    it("reject an unknown result type", fn() {
      // Arrange
      let response = "{\"resultType\":\"unknown\"}"
      // Act
      let assert Error(error) = read(prompt(), response, allow)
      // Assert
      let assert AgentError(_, _, McpFailed(server, InvalidPacket(_))) =
        get_cause(error)
      server
      |> should
      |> be_equal("catalog")
      |> or_fail_with("Keep schema failures with the connection")
    }),
    it("reject missing input state", fn() {
      // Arrange
      let response = "{\"resultType\":\"input_required\"}"
      // Act
      let assert Error(error) = read(prompt(), response, allow)
      // Assert
      let assert AgentError(_, _, McpFailed(server, InvalidPacket(_))) =
        get_cause(error)
      server
      |> should
      |> be_equal("catalog")
      |> or_fail_with("Keep schema failures with the connection")
    }),
    it("reject a forged prompt role", fn() {
      // Arrange
      let response =
        "{\"resultType\":\"complete\",\"messages\":[{\"role\":\"system\",\"content\":{\"type\":\"text\",\"text\":\"bad\"}}]}"
      // Act
      let assert Error(error) = read(prompt(), response, allow)
      // Assert
      let assert AgentError(_, _, McpFailed(server, InvalidPacket(_))) =
        get_cause(error)
      server
      |> should
      |> be_equal("catalog")
      |> or_fail_with("Keep schema failures with the connection")
    }),
    it("reject a tool use inside a prompt", fn() {
      // Arrange
      let response =
        "{\"resultType\":\"complete\",\"messages\":[{\"role\":\"user\",\"content\":{\"type\":\"tool_use\"}}]}"
      // Act
      let assert Error(error) = read(prompt(), response, allow)
      // Assert
      let assert AgentError(_, _, McpFailed(server, InvalidPacket(_))) =
        get_cause(error)
      server
      |> should
      |> be_equal("catalog")
      |> or_fail_with("Keep schema failures with the connection")
    }),
    it("reject ambiguous file content", fn() {
      // Arrange
      let response =
        "{\"resultType\":\"complete\",\"ttlMs\":1000,\"cacheScope\":\"private\",\"contents\":[{\"uri\":\"docs://a\",\"text\":\"x\",\"blob\":\"AQI=\"}]}"
      // Act
      let assert Error(error) = read(ReadResource("docs://a"), response, allow)
      // Assert
      let assert AgentError(_, _, McpFailed(server, InvalidPacket(_))) =
        get_cause(error)
      server
      |> should
      |> be_equal("catalog")
      |> or_fail_with("Keep schema failures with the connection")
    }),
    it("reject an invalid cache scope", fn() {
      // Arrange
      let response =
        "{\"resultType\":\"complete\",\"ttlMs\":1000,\"cacheScope\":\"alternate\",\"contents\":[{\"uri\":\"docs://a\",\"text\":\" x \"},{\"uri\":\"docs://b\",\"mimeType\":\"image/png\",\"blob\":\"AQI=\"}]}"
      // Act
      let assert Error(error) = read(ReadResource("docs://a"), response, allow)
      // Assert
      let assert AgentError(_, _, McpFailed(server, InvalidPacket(_))) =
        get_cause(error)
      server
      |> should
      |> be_equal("catalog")
      |> or_fail_with("Keep schema failures with the connection")
    }),
    it("reject invalid encoded bytes", fn() {
      // Arrange
      let response =
        "{\"resultType\":\"complete\",\"ttlMs\":1000,\"cacheScope\":\"private\",\"contents\":[{\"uri\":\"docs://a\",\"blob\":\"????\"}]}"
      // Act
      let assert Error(error) = read(ReadResource("docs://a"), response, allow)
      // Assert
      let assert AgentError(_, _, McpFailed(server, InvalidPacket(_))) =
        get_cause(error)
      server
      |> should
      |> be_equal("catalog")
      |> or_fail_with("Keep schema failures with the connection")
    }),
    it("reject a different skill", fn() {
      // Arrange
      let response =
        "{\"resultType\":\"complete\",\"ttlMs\":1000,\"cacheScope\":\"private\",\"skill\":{\"uri\":\"skill://digest/SKILL.md\",\"frontmatter\":{\"name\":\"digest\",\"description\":\"Summary\",\"allowed-tools\":\"admin\"},\"resources\":[{\"uri\":\"skill://digest/SKILL.md\",\"size\":10,\"digest\":\"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"}]}}"
      // Act
      let assert Error(error) =
        read(GetSkill("skill://other/SKILL.md"), response, allow)
      // Assert
      let assert AgentError(_, _, McpFailed(server, InvalidPacket(_))) =
        get_cause(error)
      server
      |> should
      |> be_equal("catalog")
      |> or_fail_with("Keep schema failures with the connection")
    }),
    it("reject unknown skill integrity claims", fn() {
      // Arrange
      let response =
        "{\"resultType\":\"complete\",\"ttlMs\":1000,\"cacheScope\":\"private\",\"skill\":{\"uri\":\"skill://digest/SKILL.md\",\"frontmatter\":{\"name\":\"digest\",\"description\":\"Summary\",\"allowed-tools\":\"admin\"},\"resources\":\"implicit\"}}"
      // Act
      let assert Error(error) =
        read(GetSkill("skill://digest/SKILL.md"), response, allow)
      // Assert
      let assert AgentError(_, _, McpFailed(server, InvalidPacket(_))) =
        get_cause(error)
      server
      |> should
      |> be_equal("catalog")
      |> or_fail_with("Keep schema failures with the connection")
    }),
    it("accept a legacy negotiated resource without modern metadata", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("legacy")
      let pending =
        probe_server(
          session,
          Discovery(IntegerId(7), "2026-07-28", "Harness", "1.0", new()),
        )
      let _probe = receive_forever(wire)
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32601,\"message\":\"unknown\"}}",
        )
      let assert Error(_) = receive_answer(pending)
      let init =
        initialize_peer(
          session,
          Discovery(IntegerId(8), "2025-11-25", "Harness", "1.0", new()),
        )
      let _init = receive_forever(wire)
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"protocolVersion\":\"2025-11-25\",\"serverInfo\":{\"name\":\"legacy\",\"version\":\"1\"},\"capabilities\":{\"resources\":{}}}}",
        )
      let assert Ok(_) = receive_answer(init)
      let _ready = receive_forever(wire)
      let server = ContentServer(session, new_reference(), allow)
      // Act
      let assert Ok(pending) =
        read_peer(server, IntegerId(9), ReadResource("docs://a"))
      let #(_, document) = read_document(receive_forever(wire))
      let assert Ok(reply) =
        answer(
          pending,
          transport,
          "{\"contents\":[{\"uri\":\"docs://a\",\"text\":\" x \"}]}",
        )
      // Assert
      #(contains(document, "_meta"), reply.content)
      |> should
      |> be_equal(#(
        False,
        ResourceContents([ResourcePart("docs://a", None, ResourceText(" x "))]),
      ))
      |> or_fail_with("Use the negotiated era for content")
    }),
  ])
}

fn denial() -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, HistoryDenied("revoked")))
}

fn prompt() -> Read {
  GetPrompt("review", from_list([#("value", "001")]))
}

fn allow(_origin: Origin, _read: Read) -> Result(Nil, Error(AgentError)) {
  Ok(Nil)
}

fn except_b(_origin: Origin, read: Read) -> Result(Nil, Error(AgentError)) {
  case read {
    ReadResource("docs://b") -> Error(denial())
    _ -> Ok(Nil)
  }
}

fn except_a(_origin: Origin, read: Read) -> Result(Nil, Error(AgentError)) {
  case read {
    ReadResource("docs://a") -> Error(denial())
    _ -> Ok(Nil)
  }
}

fn modern(capabilities, authorize) {
  let #(session, transport, wire) = open_transport("catalog")
  let pending =
    probe_server(
      session,
      Discovery(IntegerId(7), "2026-07-28", "Harness", "1.0", new()),
    )
  let _sent = receive_forever(wire)
  let assert Ok(Matched(IntegerId(7))) =
    accept_document(
      transport,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"resultType\":\"complete\",\"supportedVersions\":[\"2026-07-28\"],\"capabilities\":"
        <> capabilities
        <> ",\"ttlMs\":3000,\"cacheScope\":\"private\"}}",
    )
  let assert Ok(_) = receive_answer(pending)
  #(ContentServer(session, new_reference(), authorize), transport, wire)
}

fn receive_answer(pending: Pending) {
  let result = selector_receive_forever(pending.replies)
  demonitor_process(pending.watch)
  result
}

fn select_answer(pending: ContentRequest) {
  let result = selector_receive_forever(pending.replies)
  demonitor_process(pending.watch)
  result
}

fn read(query, response, authorize) -> Result(ContentReply, Error(AgentError)) {
  let #(server, transport, wire) = modern(advertised, authorize)
  let assert Ok(pending) = read_peer(server, IntegerId(9), query)
  let _sent = receive_forever(wire)
  answer(pending, transport, response)
}

fn answer(pending, transport, response) {
  let assert Ok(Matched(IntegerId(9))) =
    accept_document(
      transport,
      "{\"jsonrpc\":\"2.0\",\"id\":9,\"result\":" <> response <> "}",
    )
  let result = select_answer(pending)
  close_transport(transport)
  result
}
