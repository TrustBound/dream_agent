//// Correlation through the public wire and monitor interfaces.

import dream_access.{Actor, ForPerson, Principal}
import dream_agent/action.{AttemptId}
import dream_agent/anthropic_test.{request as model_input}
import dream_agent/error.{type AgentError, AgentError}
import dream_agent/failure.{
  type McpFailure, CatalogAudienceChanged, ConnectionLost, CredentialChanged,
  CredentialConnectionChanged, CredentialLoadCrashed, CredentialSendCrashed,
  DiscoveryConflict, InvalidDocument, InvalidEnvelope, InvalidEvent,
  InvalidHttpResponse, InvalidPacket, OperationDenied, PostFailed,
  PostInterrupted, RejectedPost, RemoteFailure, RepeatedMember,
  ResponseUnreadable, ReusedRequest, StreamBroken, ToolListChanged,
  UnmatchedResponse, WrongResponse,
}
import dream_agent/identity.{type RpcId, IntegerId, RunId, TextId}
import dream_agent/limit.{Reservation}
import dream_agent/mcp.{
  type Answer, type CatalogRequest, type Discovery, type HttpResponse,
  type HttpTransport, type Incoming, type Outbound, type Pending, type Post,
  type RootRequest, type Session, type ToolCall, type Transport, Accept, Call,
  Cancel, CatalogQuery, CredentialTransport, Decline, Discovering, Discovery,
  ElicitationModes, ElicitationRequested, HttpResponse, HttpTransport,
  Inconclusive, Initializing, InvalidDiscovery, InvalidInitialization,
  InvalidOffer, Legacy, LegacyHandshake, Matched, Modern, ModernRejected,
  Notification, PeerRequest, Post, PostNotice, Primed, RootsRequested, Sampled,
  Sampling, SamplingRequested, ToolCall, ToolOffer, Undiscovered,
  VersionRequired, Withheld, start_request,
}
import dream_agent/message.{UserMessage, UserText}
import dream_agent/mock_model.{Closed, Exchange, Received, create_text_reply}
import dream_agent/oauth.{
  type CredentialBinding, type Resource, ClientId, Credential, CredentialBinding,
  CredentialId, Issuer, Resource,
}
import dream_agent/outcome.{McpFailed}
import dream_agent/provider.{
  Admission, BudgetEntry, BudgetRefused, ModelAttempt, ModelReceived,
  ModelRequest, Recorded,
}
import dream_agent/sandbox.{
  type Sandbox, Request, Sandbox, Scope, start_session, stop_session,
}
import dream_agent/schema.{build_schema, field, string_schema}
import dream_agent/usage.{Usage}
import dream_errors.{
  type Error, Conflict, Failed, Invalid, NotFound, Unavailable,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{namespace_url, nil}
import gleam/dict.{from_list, get, insert, new}
import gleam/dynamic.{int, string}
import gleam/dynamic/decode.{DecodeError, dynamic}
import gleam/erlang/process.{
  type Subject, demonitor_process, kill, new_subject, receive_forever,
  selector_receive_forever, send, spawn, spawn_unlinked,
}
import gleam/erlang/reference.{new as new_reference}
import gleam/json.{object, parse as parse_json, string as json_string}
import gleam/option.{type Option, None, Some}
import gleam/result.{is_error}
import gleam/set.{from_list as scope_set}
import gleam/time/duration.{milliseconds, nanoseconds}
import script_support.{load_script_events}
import snippets/adapter.{capabilities}
import snippets/credential_post.{post_with_grant}
import snippets/finish_fixture.{finish_fixture}
import snippets/mcp_discovery.{probe_server, read_protocol}
import snippets/mcp_legacy.{answer_peer, expects_reply, initialize_peer}
import snippets/mcp_post.{read_document, send_request}
import snippets/mcp_request.{start_ping}
import snippets/mcp_transport.{accept_document, close_transport, open_transport}
import snippets/modern_tools.{discover_tools, invoke_tool, read_revision}
import snippets/peer_callbacks.{sample_model, share_paths}
import snippets/scenario.{scenario}
import snippets/scripted_model.{scripted_model}
import snippets/tool_catalog.{check_freshness, next_page, request_catalog}

type CredentialEvent {
  Loaded(CredentialBinding)
  Posted(Resource, String, Post)
  Finished
}

type Source {
  Stored(CredentialBinding)
  Revoked
  CrashRead
  CrashSend
}

pub fn tests() -> TestSuite {
  describe("MCP connection", [
    it("expire a catalog at the exact advertised millisecond", fn() {
      // Arrange
      let query = catalog_query()
      let #(session, transport, _, catalog) = load_page(query, "5")
      let assert Ok(current) = read_revision(session)
      // Act
      let actual = #(
        check_freshness(catalog, current, query, nanoseconds(4_999_999)),
        check_freshness(catalog, current, query, milliseconds(5)),
        check_freshness(catalog, current, query, nanoseconds(-1)),
      )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(True, False, False))
      |> or_fail_with(
        "The boundary is exclusive and negative age is inconclusive",
      )
    }),
    it("keep a whole number expressed with a decimal point", fn() {
      // Arrange
      let query = catalog_query()
      let #(_, transport, _, catalog) = load_page(query, "2.0")
      // Act
      let actual =
        check_freshness(catalog, catalog.revision, query, milliseconds(1))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with("The numeric lifetime is two whole milliseconds")
    }),
    it("treat zero as immediately stale", fn() {
      // Arrange
      let query = catalog_query()
      let #(_, transport, _, catalog) = load_page(query, "0")
      // Act
      let actual =
        check_freshness(catalog, catalog.revision, query, milliseconds(0))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(False)
      |> or_fail_with("Zero cannot establish freshness")
    }),
    it("keep a negative lifetime only as original evidence", fn() {
      // Arrange
      let query = catalog_query()
      let #(_, transport, _, catalog) = load_page(query, "-1")
      // Act
      let actual = #(
        get(catalog.metadata, "ttlMs"),
        check_freshness(catalog, catalog.revision, query, milliseconds(0)),
      )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(int(-1)), False))
      |> or_fail_with("A negative hint cannot establish freshness")
    }),
    it("avoid rounding a fractional lifetime into a usable duration", fn() {
      // Arrange
      let query = catalog_query()
      let #(_, transport, _, catalog) = load_page(query, "3.5")
      // Act
      let actual =
        check_freshness(catalog, catalog.revision, query, milliseconds(1))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(False)
      |> or_fail_with("A fractional hint cannot authorize reuse")
    }),
    it("exclude multi-round input from catalog reuse", fn() {
      // Arrange
      let query =
        CatalogQuery(
          new_reference(),
          from_list([#("inputResponses", object([]))]),
        )
      let #(_, transport, _, catalog) = load_page(query, "5")
      // Act
      let actual =
        check_freshness(catalog, catalog.revision, query, milliseconds(0))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(False)
      |> or_fail_with("Input responses depend on previous user choices")
    }),
    it("exclude continuation state from multi-round request caching", fn() {
      // Arrange
      let query =
        CatalogQuery(
          new_reference(),
          from_list([#("requestState", json_string("state"))]),
        )
      let #(_, transport, _, catalog) = load_page(query, "5")
      // Act
      let actual =
        check_freshness(catalog, catalog.revision, query, milliseconds(0))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(False)
      |> or_fail_with("Request state is not an ordinary pagination cursor")
    }),
    it("bind freshness and continuation to the original audience", fn() {
      // Arrange
      let #(_, transport, _, catalog) = load_page(catalog_query(), "5")
      let assert Some(next) = catalog.continuation
      let changed = catalog_query()
      // Act
      let actual = #(
        check_freshness(catalog, catalog.revision, changed, milliseconds(1)),
        next_page(next, IntegerId(9), changed.audience),
      )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        False,
        Error(Conflict(
          "MCP catalog audience changed",
          cause(CatalogAudienceChanged),
        )),
      ))
      |> or_fail_with("A changed credential context must start its own request")
    }),
    it("invalidate a fresh page and its continuation on a list change", fn() {
      // Arrange
      let query = catalog_query()
      let #(session, transport, _, catalog) = load_page(query, "5")
      let assert Some(next) = catalog.continuation
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\"}",
        )
      let assert Ok(current) = read_revision(session)
      // Act
      let assert Ok(request) = next_page(next, IntegerId(9), query.audience)
      let actual = #(
        check_freshness(catalog, current, query, milliseconds(1)),
        receive_catalog(request),
      )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        False,
        Error(Conflict("MCP tool list changed", cause(ToolListChanged))),
      ))
      |> or_fail_with("A continuation cannot cross a changed list")
    }),
    it(
      "request the exact opaque cursor and apply the next page's own lifetime",
      fn() {
        // Arrange
        let query =
          CatalogQuery(
            new_reference(),
            from_list([#("filter", json_string("local"))]),
          )
        let #(_, transport, wire, first) = load_page(query, "0")
        let assert Some(next) = first.continuation
        let later =
          CatalogQuery(
            ..query,
            parameters: insert(
              query.parameters,
              "cursor",
              json_string("a+/==?"),
            ),
          )
        let assert Ok(expected) =
          parse_json(
            "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/list\",\"params\":{\"filter\":\"local\",\"cursor\":\"a+/==?\",\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientInfo\":{\"name\":\"Harness\",\"version\":\"1.0\"},\"io.modelcontextprotocol/clientCapabilities\":{}}}}",
            dynamic,
          )
        // Act
        let assert Ok(request) = next_page(next, IntegerId(9), query.audience)
        let #(_, document) = read_document(receive_forever(wire))
        let assert Ok(_) =
          accept_document(
            transport,
            "{\"jsonrpc\":\"2.0\",\"id\":9,\"result\":{\"resultType\":\"complete\",\"cacheScope\":\"private\",\"ttlMs\":7,\"tools\":[]}}",
          )
        let assert Ok(last) = receive_catalog(request)
        let actual = #(
          parse_json(document, dynamic),
          last.continuation,
          check_freshness(last, first.revision, later, milliseconds(6)),
          check_freshness(last, first.revision, query, milliseconds(6)),
        )
        close_transport(transport)
        // Assert
        actual
        |> should
        |> be_equal(#(Ok(expected), None, True, False))
        |> or_fail_with(
          "Request only the chosen page and never reuse it for the first page",
        )
      },
    ),
    it("reject a change of scope on a subsequent page", fn() {
      // Arrange
      let query = catalog_query()
      let #(_, transport, wire, first) = load_page(query, "10")
      let assert Some(next) = first.continuation
      let assert Ok(request) = next_page(next, IntegerId(9), query.audience)
      let _sent = receive_forever(wire)
      // Act
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":9,\"result\":{\"resultType\":\"complete\",\"cacheScope\":\"public\",\"ttlMs\":7,\"tools\":[]}}",
        )
      let actual = receive_catalog(request)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid MCP message",
          cause(
            InvalidPacket([
              DecodeError("original cache scope", "String", ["cacheScope"]),
            ]),
          ),
        )),
      )
      |> or_fail_with("A private list cannot become public on the next page")
    }),
    it("return connection loss through a pending catalog selector", fn() {
      // Arrange
      let #(session, transport, wire) = open_modern()
      let assert Ok(revision) = read_revision(session)
      let request = request_catalog(revision, IntegerId(8), catalog_query())
      let _sent = receive_forever(wire)
      // Act
      close_transport(transport)
      let actual = receive_catalog(request)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Unavailable("MCP connection closed", cause(ConnectionLost))),
      )
      |> or_fail_with("Retain the original connection failure")
    }),
    it(
      "report an invalidated catalog request before dispatch and leave the ID unused",
      fn() {
        // Arrange
        let #(session, transport, wire) = open_modern()
        let assert Ok(original) = read_revision(session)
        let assert Ok(_) =
          accept_document(
            transport,
            "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\"}",
          )
        let assert Ok(latest) = read_revision(session)
        // Act
        let stale =
          receive_catalog(request_catalog(
            original,
            IntegerId(8),
            catalog_query(),
          ))
        let pending = request_catalog(latest, IntegerId(8), catalog_query())
        let _sent = receive_forever(wire)
        let assert Ok(Matched(IntegerId(8))) =
          accept_document(
            transport,
            "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"resultType\":\"complete\",\"ttlMs\":0,\"cacheScope\":\"private\",\"tools\":[]}}",
          )
        let assert Ok(catalog) = receive_catalog(pending)
        let actual = #(stale, catalog.revision)
        close_transport(transport)
        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(Conflict("MCP tool list changed", cause(ToolListChanged))),
          latest,
        ))
        |> or_fail_with("Only the submitted request owns that ID")
      },
    ),
    it(
      "keep tool order, annotations and private list evidence on the original revision",
      fn() {
        // Arrange
        let #(session, transport, wire) = open_modern()
        let assert Ok(revision) = read_revision(session)
        let request = request_catalog(revision, IntegerId(8), catalog_query())
        let _sent = receive_forever(wire)
        let assert Ok(hints) = parse_json("{\"readOnlyHint\":true}", dynamic)
        let fields =
          from_list([#("type", string("object")), #("x-extra", int(42))])
        let details =
          from_list([#("annotations", hints), #("title", string("original"))])
        let metadata =
          from_list([
            #("resultType", string("complete")),
            #("ttlMs", int(0)),
            #("cacheScope", string("private")),
            #("nextCursor", string("opaque")),
            #("more", int(1)),
          ])
        // Act
        let assert Ok(Matched(IntegerId(8))) =
          accept_document(
            transport,
            "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"resultType\":\"complete\",\"ttlMs\":0,\"cacheScope\":\"private\",\"more\":1,\"nextCursor\":\"opaque\",\"tools\":[{\"name\":\"lookup\",\"inputSchema\":{\"type\":\"object\",\"x-extra\":42},\"annotations\":{\"readOnlyHint\":true},\"title\":\"original\"},{\"name\":\"other\",\"inputSchema\":{\"type\":\"object\"}}]}}",
          )
        let assert Ok(catalog) = receive_catalog(request)
        let actual = #(catalog.revision, catalog.tools, catalog.metadata)
        close_transport(transport)
        // Assert
        actual
        |> should
        |> be_equal(#(
          revision,
          [
            ToolOffer("lookup", fields, details),
            ToolOffer("other", from_list([#("type", string("object"))]), new()),
          ],
          metadata,
        ))
        |> or_fail_with(
          "Retain untrusted evidence without treating the read-only claim as permission",
        )
      },
    ),
    it(
      "refuse a prepared call after a change between delivery and selection",
      fn() {
        // Arrange
        let #(session, transport, wire) = open_modern()
        let assert Ok(original) = read_revision(session)
        let request = request_catalog(original, IntegerId(9), catalog_query())
        let _sent = receive_forever(wire)
        let assert Ok(Matched(IntegerId(9))) =
          accept_document(
            transport,
            "{\"jsonrpc\":\"2.0\",\"id\":9,\"result\":{\"resultType\":\"complete\",\"ttlMs\":3.5,\"cacheScope\":\"public\",\"tools\":[{\"name\":\"lookup\",\"inputSchema\":{\"type\":\"object\"}}]}}",
          )
        let assert Ok(_) =
          accept_document(
            transport,
            "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\"}",
          )
        // Act
        let assert Ok(catalog) = receive_catalog(request)
        let assert Ok(pending) =
          invoke_tool(catalog.revision, build_checked_tool())
        let actual = load_answer(pending)
        close_transport(transport)
        // Assert
        actual
        |> should
        |> be_equal(
          Error(Conflict("MCP tool list changed", cause(ToolListChanged))),
        )
        |> or_fail_with("Never pair a queued reply with a newer revision")
      },
    ),
    it(
      "preserve an in-flight list invalidation before decoding the reply",
      fn() {
        // Arrange
        let #(session, transport, wire) = open_modern()
        let assert Ok(original) = read_revision(session)
        let request = request_catalog(original, IntegerId(8), catalog_query())
        let _sent = receive_forever(wire)
        let assert Ok(_) =
          accept_document(
            transport,
            "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\"}",
          )
        // Act
        let assert Ok(_) =
          accept_document(
            transport,
            "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{}}",
          )
        let actual = receive_catalog(request)
        close_transport(transport)
        // Assert
        actual
        |> should
        |> be_equal(
          Error(Conflict("MCP tool list changed", cause(ToolListChanged))),
        )
        |> or_fail_with(
          "Keep the revision error ahead of the malformed stale response",
        )
      },
    ),
    it("accept an empty tool result on the HTTP path", fn() {
      // Arrange
      let #(session, transport, wire) = open_modern()
      let assert Ok(revision) = read_revision(session)
      let request = request_catalog(revision, IntegerId(8), catalog_query())
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(200, "application/json", [
              Ok(<<
                "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"resultType\":\"complete\",\"cacheScope\":\"public\",\"ttlMs\":0,\"tools\":[]}}":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let assert Ok(Nil) = send_request(outgoing, http)
      let assert Ok(catalog) = receive_catalog(request)
      let actual = #(catalog.revision, catalog.tools)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(revision, []))
      |> or_fail_with("An empty result is a valid observation")
    }),
    it("reject a different result kind", fn() {
      // Arrange
      let message =
        "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"resultType\":\"unexpected\",\"cacheScope\":\"private\",\"ttlMs\":0,\"tools\":[]}}"
      // Act
      let actual = read_bad_catalog(message)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid MCP message",
          cause(
            InvalidPacket([
              DecodeError("complete result", "String", ["resultType"]),
            ]),
          ),
        )),
      )
      |> or_fail_with("Report only the invalid field path and wire shape")
    }),
    it("reject an unknown reuse scope", fn() {
      // Arrange
      let message =
        "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"resultType\":\"complete\",\"cacheScope\":\"untrusted\",\"ttlMs\":0,\"tools\":[]}}"
      // Act
      let actual = read_bad_catalog(message)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid MCP message",
          cause(
            InvalidPacket([
              DecodeError("public or private cache scope", "String", [
                "cacheScope",
              ]),
            ]),
          ),
        )),
      )
      |> or_fail_with("Report only the invalid field path and wire shape")
    }),
    it("retain the path of a malformed lifetime", fn() {
      // Arrange
      let message =
        "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"resultType\":\"complete\",\"cacheScope\":\"private\",\"ttlMs\":\"forever\",\"tools\":[]}}"
      // Act
      let actual = read_bad_catalog(message)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid MCP message",
          cause(InvalidPacket([DecodeError("Int", "String", ["ttlMs"])])),
        )),
      )
      |> or_fail_with("Report only the invalid field path and wire shape")
    }),
    it("reject a malformed continuation without discarding it", fn() {
      // Arrange
      let message =
        "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"resultType\":\"complete\",\"cacheScope\":\"private\",\"ttlMs\":0,\"tools\":[],\"nextCursor\":4}}"
      // Act
      let actual = read_bad_catalog(message)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid MCP message",
          cause(InvalidPacket([DecodeError("String", "Int", ["nextCursor"])])),
        )),
      )
      |> or_fail_with("Report only the invalid field path and wire shape")
    }),
    it("preserve the offending tool position on a missing input schema", fn() {
      // Arrange
      let message =
        "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"resultType\":\"complete\",\"cacheScope\":\"private\",\"ttlMs\":0,\"tools\":[{\"name\":\"secret\"}]}}"
      // Act
      let actual = read_bad_catalog(message)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid MCP message",
          cause(
            InvalidPacket([
              DecodeError("Field", "Nothing", ["tools", "0", "inputSchema"]),
            ]),
          ),
        )),
      )
      |> or_fail_with("Report only the invalid field path and wire shape")
    }),
    it(
      "reject a later non-object schema without returning a partial catalog",
      fn() {
        // Arrange
        let message =
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"resultType\":\"complete\",\"cacheScope\":\"private\",\"ttlMs\":0,\"tools\":[{\"name\":\"first\",\"inputSchema\":{\"type\":\"object\"}},{\"name\":\"private\",\"inputSchema\":{\"type\":\"array\"}}]}}"
        // Act
        let actual = read_bad_catalog(message)
        // Assert
        actual
        |> should
        |> be_equal(
          Error(Invalid(
            "Invalid MCP message",
            cause(
              InvalidPacket([
                DecodeError("object input schema", "String", [
                  "tools",
                  "1",
                  "inputSchema",
                  "type",
                ]),
              ]),
            ),
          )),
        )
        |> or_fail_with("Report only the invalid field path and wire shape")
      },
    ),

    it("send with an exact grant and unchanged request document", fn() {
      // Arrange
      let source =
        Stored(
          CredentialBinding(
            ..grant(),
            scopes: scope_set(["write", "read", "read"]),
          ),
        )
      // Act
      let actual = observe_send(source)
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(Nil), Ok(new()), [Loaded(grant()), posted()]))
      |> or_fail_with(
        "Expected to send with an exact grant and unchanged request document",
      )
    }),
    it("withhold a credential after a changed grant ID", fn() {
      // Arrange
      let source =
        Stored(CredentialBinding(..grant(), id: CredentialId(namespace_url)))
      // Act
      let actual = observe_send(source)
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Stored credential binding changed",
            cause(CredentialChanged),
          )),
          Error(Invalid(
            "Stored credential binding changed",
            cause(CredentialChanged),
          )),
          [Loaded(grant())],
        ),
      )
      |> or_fail_with(
        "Expected to withhold a credential after a changed grant ID",
      )
    }),
    it("withhold a credential after a changed organization", fn() {
      // Arrange
      let source = Stored(CredentialBinding(..grant(), organization: "blue"))
      // Act
      let actual = observe_send(source)
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Stored credential binding changed",
            cause(CredentialChanged),
          )),
          Error(Invalid(
            "Stored credential binding changed",
            cause(CredentialChanged),
          )),
          [Loaded(grant())],
        ),
      )
      |> or_fail_with(
        "Expected to withhold a credential after a changed organization",
      )
    }),
    it("withhold a credential after a changed account", fn() {
      // Arrange
      let source = Stored(CredentialBinding(..grant(), account: "kim"))
      // Act
      let actual = observe_send(source)
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Stored credential binding changed",
            cause(CredentialChanged),
          )),
          Error(Invalid(
            "Stored credential binding changed",
            cause(CredentialChanged),
          )),
          [Loaded(grant())],
        ),
      )
      |> or_fail_with(
        "Expected to withhold a credential after a changed account",
      )
    }),
    it("withhold a credential after a changed issuer", fn() {
      // Arrange
      let source =
        Stored(
          CredentialBinding(
            ..grant(),
            issuer: Issuer("https://auth.test/other"),
          ),
        )
      // Act
      let actual = observe_send(source)
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Stored credential binding changed",
            cause(CredentialChanged),
          )),
          Error(Invalid(
            "Stored credential binding changed",
            cause(CredentialChanged),
          )),
          [Loaded(grant())],
        ),
      )
      |> or_fail_with(
        "Expected to withhold a credential after a changed issuer",
      )
    }),
    it("withhold a credential after a changed resource", fn() {
      // Arrange
      let source =
        Stored(
          CredentialBinding(
            ..grant(),
            resource: Resource("https://tools.test/other"),
          ),
        )
      // Act
      let actual = observe_send(source)
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Stored credential binding changed",
            cause(CredentialChanged),
          )),
          Error(Invalid(
            "Stored credential binding changed",
            cause(CredentialChanged),
          )),
          [Loaded(grant())],
        ),
      )
      |> or_fail_with(
        "Expected to withhold a credential after a changed resource",
      )
    }),
    it("withhold a credential after a changed client", fn() {
      // Arrange
      let source =
        Stored(CredentialBinding(..grant(), client_id: ClientId("other")))
      // Act
      let actual = observe_send(source)
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Stored credential binding changed",
            cause(CredentialChanged),
          )),
          Error(Invalid(
            "Stored credential binding changed",
            cause(CredentialChanged),
          )),
          [Loaded(grant())],
        ),
      )
      |> or_fail_with(
        "Expected to withhold a credential after a changed client",
      )
    }),
    it("withhold a credential after a changed scope set", fn() {
      // Arrange
      let source =
        Stored(CredentialBinding(..grant(), scopes: scope_set(["read"])))
      // Act
      let actual = observe_send(source)
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Stored credential binding changed",
            cause(CredentialChanged),
          )),
          Error(Invalid(
            "Stored credential binding changed",
            cause(CredentialChanged),
          )),
          [Loaded(grant())],
        ),
      )
      |> or_fail_with(
        "Expected to withhold a credential after a changed scope set",
      )
    }),
    it("withhold a credential after a changed scope case", fn() {
      // Arrange
      let source =
        Stored(
          CredentialBinding(..grant(), scopes: scope_set(["Read", "write"])),
        )
      // Act
      let actual = observe_send(source)
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Invalid(
            "Stored credential binding changed",
            cause(CredentialChanged),
          )),
          Error(Invalid(
            "Stored credential binding changed",
            cause(CredentialChanged),
          )),
          [Loaded(grant())],
        ),
      )
      |> or_fail_with(
        "Expected to withhold a credential after a changed scope case",
      )
    }),
    it("preserve a credential store failure before a send", fn() {
      // Arrange
      let source = Revoked
      // Act
      let actual = observe_send(source)
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Unavailable("MCP connection closed", cause(ConnectionLost))),
          Error(Unavailable("MCP connection closed", cause(ConnectionLost))),
          [Loaded(grant())],
        ),
      )
      |> or_fail_with(
        "Expected to preserve a credential store failure before a send",
      )
    }),
    it("redact a credential load exception", fn() {
      // Arrange
      let source = CrashRead
      // Act
      let actual = observe_send(source)
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Failed(
            "Credential loading crashed",
            cause(CredentialLoadCrashed),
          )),
          Error(Failed(
            "Credential loading crashed",
            cause(CredentialLoadCrashed),
          )),
          [Loaded(grant())],
        ),
      )
      |> or_fail_with("Expected to redact a credential load exception")
    }),
    it("redact a credential send exception", fn() {
      // Arrange
      let source = CrashSend
      // Act
      let actual = observe_send(source)
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(Failed(
            "Credential transport crashed",
            cause(CredentialSendCrashed),
          )),
          Error(Failed(
            "Credential transport crashed",
            cause(CredentialSendCrashed),
          )),
          [Loaded(grant()), posted()],
        ),
      )
      |> or_fail_with("Expected to redact a credential send exception")
    }),
    it(
      "refuse another connection with the same server name before lookup",
      fn() {
        // Arrange
        let #(session, connection, wire) = open_transport("catalog")
        let #(_, other, _) = open_transport("catalog")
        let pending = start_ping(session, IntegerId(7))
        let outbound = receive_forever(wire)
        let events = new_subject()
        let wrong = credential_transport(other, Stored(grant()), events)
        let correct = credential_transport(connection, Stored(grant()), events)
        // Act
        let refused = post_with_grant(outbound, wrong)
        let result = post_with_grant(outbound, correct)
        send(events, Finished)
        let actual = #(
          refused,
          result,
          load_answer(pending),
          get_events(events),
        )
        close_transport(other)
        close_transport(connection)
        // Assert
        actual
        |> should
        |> be_equal(
          #(
            Error(Invalid(
              "Credential transport belongs to another connection",
              cause(CredentialConnectionChanged),
            )),
            Ok(Nil),
            Ok(new()),
            [Loaded(grant()), posted()],
          ),
        )
        |> or_fail_with(
          "Expected only the bound connection to claim and send the request",
        )
      },
    ),

    it("preserve negotiated metadata on tools/list", fn() {
      // Arrange
      let #(session, transport, wire) = open_modern()
      let assert Ok(revision) = read_revision(session)
      let assert Ok(expected) =
        parse_json(
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"tools/list\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientInfo\":{\"name\":\"Harness\",\"version\":\"1.0\"},\"io.modelcontextprotocol/clientCapabilities\":{}}}}",
          dynamic,
        )
      // Act
      let pending =
        discover_tools(
          revision,
          IntegerId(8),
          from_list([#("_meta", json_string("untrusted"))]),
        )
      let #(id, document) = read_document(receive_forever(wire))
      let assert Ok(decoded) = parse_json(document, dynamic)
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"resultType\":\"complete\"}}",
        )
      let assert Ok(_) = load_answer(pending)
      let actual = #(id, decoded)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(IntegerId(8), expected))
      |> or_fail_with(
        "Expected the negotiated client to preserve negotiated metadata on tools/list",
      )
    }),
    it("preserve negotiated metadata on tools/call", fn() {
      // Arrange
      let #(session, transport, wire) = open_modern()
      let assert Ok(revision) = read_revision(session)
      let assert Ok(expected) =
        parse_json(
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"tools/call\",\"params\":{\"name\":\"lookup\",\"arguments\":{\"query\":\"York\"},\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientInfo\":{\"name\":\"Harness\",\"version\":\"1.0\"},\"io.modelcontextprotocol/clientCapabilities\":{}}}}",
          dynamic,
        )
      // Act
      let assert Ok(pending) = invoke_tool(revision, build_checked_tool())
      let #(id, document) = read_document(receive_forever(wire))
      let assert Ok(decoded) = parse_json(document, dynamic)
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"resultType\":\"complete\"}}",
        )
      let assert Ok(_) = load_answer(pending)
      let actual = #(id, decoded)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(IntegerId(8), expected))
      |> or_fail_with(
        "Expected the negotiated client to preserve negotiated metadata on tools/call",
      )
    }),
    it("reject a missing required field", fn() {
      // Arrange
      let #(session, transport, wire) = open_modern()
      let assert Ok(revision) = read_revision(session)
      let call = ToolCall(..build_checked_tool(), arguments: new())
      // Act
      let assert Error(_) = invoke_tool(revision, call)
      let ping = start_ping(session, IntegerId(8))
      let actual = read_document(receive_forever(wire))
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{}}",
        )
      let assert Ok(_) = load_answer(ping)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        IntegerId(8),
        "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"ping\"}",
      ))
      |> or_fail_with(
        "Expected the negotiated client to reject a missing required field",
      )
    }),
    it("reject an unauthorized effective tool", fn() {
      // Arrange
      let #(session, transport, wire) = open_modern()
      let assert Ok(revision) = read_revision(session)
      let call = ToolCall(..build_checked_tool(), name: "remove")
      // Act
      let assert Error(_) = invoke_tool(revision, call)
      let ping = start_ping(session, IntegerId(8))
      let actual = read_document(receive_forever(wire))
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{}}",
        )
      let assert Ok(_) = load_answer(ping)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        IntegerId(8),
        "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"ping\"}",
      ))
      |> or_fail_with(
        "Expected the negotiated client to reject an unauthorized effective tool",
      )
    }),
    it("reject an unauthorized effective input", fn() {
      // Arrange
      let #(session, transport, wire) = open_modern()
      let assert Ok(revision) = read_revision(session)
      let call =
        ToolCall(
          ..build_checked_tool(),
          arguments: from_list([#("query", json_string("secret"))]),
        )
      // Act
      let assert Error(_) = invoke_tool(revision, call)
      let ping = start_ping(session, IntegerId(8))
      let actual = read_document(receive_forever(wire))
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{}}",
        )
      let assert Ok(_) = load_answer(ping)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        IntegerId(8),
        "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"ping\"}",
      ))
      |> or_fail_with(
        "Expected the negotiated client to reject an unauthorized effective input",
      )
    }),
    it("keep a modern method off a legacy connection", fn() {
      // Arrange
      let #(session, transport, _wire) = open_legacy()
      // Act
      let actual = read_revision(session) |> is_error
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with(
        "Expected the negotiated client to keep a modern method off a legacy connection",
      )
    }),
    it("discard a list returned after the catalog changes", fn() {
      // Arrange
      let #(session, transport, wire) = open_modern()
      let assert Ok(revision) = read_revision(session)
      let pending = discover_tools(revision, IntegerId(8), new())
      let _sent = receive_forever(wire)
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\"}",
        )
      // Act
      let assert Ok(Matched(IntegerId(8))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"tools\":[]}}",
        )
      let actual = load_answer(pending)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict("MCP tool list changed", cause(ToolListChanged))),
      )
      |> or_fail_with("Expected the old list to be discarded")
    }),
    it("discard a list invalidated while the HTTP post is running", fn() {
      // Arrange
      let #(session, transport, wire) = open_modern()
      let assert Ok(revision) = read_revision(session)
      let pending = discover_tools(revision, IntegerId(8), new())
      let outgoing = receive_forever(wire)
      let http =
        HttpTransport(
          fn(_) {
            let assert Ok(_) =
              accept_document(
                transport,
                "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\"}",
              )
            Ok(
              HttpResponse(200, "application/json", [
                Ok(<<
                  "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"tools\":[]}}":utf8,
                >>),
              ]),
            )
          },
          load_chunk,
          fn(_) { Nil },
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Conflict("MCP tool list changed", cause(ToolListChanged))),
        Error(Conflict("MCP tool list changed", cause(ToolListChanged))),
      ))
      |> or_fail_with(
        "Expected the post and its caller to reject the stale list",
      )
    }),
    it("reject a queued tool before HTTP dispatch after a list change", fn() {
      // Arrange
      let #(session, transport, wire) = open_modern()
      let assert Ok(revision) = read_revision(session)
      let assert Ok(pending) = invoke_tool(revision, build_checked_tool())
      let outgoing = receive_forever(wire)
      let http = build_fixture(Error(PostFailed(string("unexpected post"))))
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\"}",
        )
      // Act
      let actual = #(
        send_request(outgoing, http),
        load_answer(pending),
        send_request(outgoing, http),
      )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Conflict("MCP tool list changed", cause(ToolListChanged))),
        Error(Conflict("MCP tool list changed", cause(ToolListChanged))),
        Error(NotFound(
          "MCP request unavailable",
          cause(UnmatchedResponse(IntegerId(8))),
        )),
      ))
      |> or_fail_with(
        "Expected a stale queued call to settle once before sending",
      )
    }),
    it("retain a tool result invalidated after HTTP dispatch", fn() {
      // Arrange
      let #(session, transport, wire) = open_modern()
      let assert Ok(revision) = read_revision(session)
      let assert Ok(pending) = invoke_tool(revision, build_checked_tool())
      let outgoing = receive_forever(wire)
      let http =
        HttpTransport(
          fn(_) {
            let assert Ok(_) =
              accept_document(
                transport,
                "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\"}",
              )
            Ok(
              HttpResponse(200, "application/json", [
                Ok(<<
                  "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{}}":utf8,
                >>),
              ]),
            )
          },
          load_chunk,
          fn(_) { Nil },
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(Nil), Ok(new())))
      |> or_fail_with(
        "Expected catalog invalidation to preserve a dispatched result",
      )
    }),
    it("reject a queued listing before HTTP dispatch after a list change", fn() {
      // Arrange
      let #(session, transport, wire) = open_modern()
      let assert Ok(revision) = read_revision(session)
      let pending = discover_tools(revision, IntegerId(8), new())
      let outgoing = receive_forever(wire)
      let http = build_fixture(Error(PostFailed(string("unexpected post"))))
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\"}",
        )
      // Act
      let actual = #(
        send_request(outgoing, http),
        load_answer(pending),
        send_request(outgoing, http),
      )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Conflict("MCP tool list changed", cause(ToolListChanged))),
        Error(Conflict("MCP tool list changed", cause(ToolListChanged))),
        Error(NotFound(
          "MCP request unavailable",
          cause(UnmatchedResponse(IntegerId(8))),
        )),
      ))
      |> or_fail_with(
        "Expected a stale queued listing to settle once before sending",
      )
    }),
    it("retain an already dispatched call across a list change", fn() {
      // Arrange
      let #(session, transport, wire) = open_modern()
      let assert Ok(revision) = read_revision(session)
      let assert Ok(pending) = invoke_tool(revision, build_checked_tool())
      let _sent = receive_forever(wire)
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\"}",
        )
      // Act
      let assert Ok(Matched(IntegerId(8))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{}}",
        )
      let actual = load_answer(pending)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(new()))
      |> or_fail_with(
        "Expected the original tool result to survive catalog invalidation",
      )
    }),
    it("preserve a remote error for an invalidated list", fn() {
      // Arrange
      let #(session, transport, wire) = open_modern()
      let assert Ok(revision) = read_revision(session)
      let pending = discover_tools(revision, IntegerId(8), new())
      let _sent = receive_forever(wire)
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\"}",
        )
      // Act
      let assert Ok(Matched(IntegerId(8))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"error\":{\"code\":-32001,\"message\":\"detail\"}}",
        )
      let actual = load_answer(pending)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "MCP server returned an error",
          cause(RemoteFailure(Some(IntegerId(8)), -32_001, "detail", None)),
        )),
      )
      |> or_fail_with("Expected the original remote error")
    }),
    it("keep a fresh list while a stale response arrives out of order", fn() {
      // Arrange
      let #(session, transport, wire) = open_modern()
      let assert Ok(old) = read_revision(session)
      let earlier = discover_tools(old, IntegerId(8), new())
      let _old = receive_forever(wire)
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\"}",
        )
      let assert Ok(fresh) = read_revision(session)
      let later = discover_tools(fresh, IntegerId(9), new())
      let _fresh = receive_forever(wire)
      // Act
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":9,\"result\":{}}",
        )
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{}}",
        )
      let actual = #(load_answer(later), load_answer(earlier))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(new()),
        Error(Conflict("MCP tool list changed", cause(ToolListChanged))),
      ))
      |> or_fail_with("Expected each reply to use its own catalog revision")
    }),
    it("invalidate prepared tools on a list change", fn() {
      // Arrange
      let #(session, transport, _wire) = open_modern()
      let assert Ok(revision) = read_revision(session)
      // Act
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\"}",
        )
      let assert Ok(pending) = invoke_tool(revision, build_checked_tool())
      let actual = load_answer(pending)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict("MCP tool list changed", cause(ToolListChanged))),
      )
      |> or_fail_with(
        "Expected the negotiated client to invalidate prepared tools on a list change",
      )
    }),
    it("refuse callbacks the client did not advertise", fn() {
      // Arrange
      let #(_session, transport, wire) = open_initialized()
      let _notice = receive_forever(wire)
      // Act
      let actual = #(
        is_error(load_roots(transport)),
        is_error(load_sampling(transport)),
      )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(True, True))
      |> or_fail_with(
        "Expected the negotiated callback to refuse callbacks the client did not advertise",
      )
    }),
    it("reject sampling with missing parameters", fn() {
      // Arrange
      let #(transport, _wire) = open_callbacks()
      // Act
      let actual =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":22,\"method\":\"sampling/createMessage\"}",
        )
        |> is_error
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with(
        "Expected the negotiated callback to reject sampling with missing parameters",
      )
    }),
    it("return only the selected sandbox roots", fn() {
      // Arrange
      let #(transport, wire) = open_callbacks()
      let assert Ok(RootsRequested(request)) = load_roots(transport)
      // Act

      let assert Ok(Nil) = share_selected(request, ["file:///work"], True)
      let assert Error(_) = share_selected(request, ["file:///other"], True)
      let assert Error(_) = load_roots(transport)
      let actual = read_document(receive_forever(wire))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        IntegerId(20),
        "{\"jsonrpc\":\"2.0\",\"id\":20,\"result\":{\"roots\":[{\"uri\":\"file:///work\"}]}}",
      ))
      |> or_fail_with(
        "Expected the negotiated callback to return only the selected sandbox roots",
      )
    }),
    it("honor a sandbox denial", fn() {
      // Arrange
      let #(transport, _wire) = open_callbacks()
      let assert Ok(RootsRequested(request)) = load_roots(transport)
      // Act
      let actual =
        share_selected(request, ["file:///private"], False) |> is_error
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with(
        "Expected the negotiated callback to honor a sandbox denial",
      )
    }),
    it("refuse a non-file root", fn() {
      // Arrange
      let #(transport, _wire) = open_callbacks()
      let assert Ok(RootsRequested(request)) = load_roots(transport)
      // Act
      let actual =
        share_selected(request, ["https://example.org"], True) |> is_error
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with(
        "Expected the negotiated callback to refuse a non-file root",
      )
    }),
    it("check permission before model admission", fn() {
      // Arrange
      let #(transport, _wire) = open_callbacks()
      let assert Ok(SamplingRequested(request)) = load_sampling(transport)
      let input =
        ModelRequest(
          ..model_input([UserMessage([UserText("Hello")])]),
          model: scripted_model(),
        )
      let attempt = ModelAttempt(AttemptId(nil), input)
      let fault = Invalid("Denied", cause(InvalidEnvelope))
      let events = new_subject()
      let response =
        create_text_reply(
          "private",
          message_id: "result",
          usage: Usage(1, 2, 3, 4, 1, 1),
        )
      let #(script, provider) =
        scenario([Exchange(input, Ok(response))], events, fn(_) {
          capabilities()
        })
      let control =
        Admission(
          fn(_) { Ok(Nil) },
          fn(_, _) { Ok([BudgetEntry("run", Reservation)]) },
          fn(_, _, _) { Ok(Nil) },
        )
      let plan =
        Sampling(fn(_) { Ok(attempt) }, provider, control, new_subject(), fn(_) {
          Ok(
            from_list([
              #("model", json_string("approved")),
              #("role", json_string("assistant")),
              #(
                "content",
                object([
                  #("type", json_string("text")),
                  #("text", json_string("reviewed")),
                ]),
              ),
            ]),
          )
        })
      let selected = Sampling(..plan, authorize: fn(_) { Error(fault) })
      // Act
      let assert Error(_) = sample_model(request, selected)
      let assert Error(_) = sample_model(request, selected)
      finish_fixture(script)
      let actual = load_script_events(events)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal([Closed([Exchange(input, Ok(response))])])
      |> or_fail_with(
        "Expected the negotiated callback to check permission before model admission",
      )
    }),
    it("keep a budget refusal out of the provider", fn() {
      // Arrange
      let #(transport, _wire) = open_callbacks()
      let assert Ok(SamplingRequested(request)) = load_sampling(transport)
      let input =
        ModelRequest(
          ..model_input([UserMessage([UserText("Hello")])]),
          model: scripted_model(),
        )
      let attempt = ModelAttempt(AttemptId(nil), input)
      let fault = Invalid("Denied", cause(InvalidEnvelope))
      let events = new_subject()
      let response =
        create_text_reply(
          "private",
          message_id: "result",
          usage: Usage(1, 2, 3, 4, 1, 1),
        )
      let #(script, provider) =
        scenario([Exchange(input, Ok(response))], events, fn(_) {
          capabilities()
        })
      let control =
        Admission(
          fn(_) { Ok(Nil) },
          fn(_, _) { Ok([BudgetEntry("run", Reservation)]) },
          fn(_, _, _) { Ok(Nil) },
        )
      let plan =
        Sampling(fn(_) { Ok(attempt) }, provider, control, new_subject(), fn(_) {
          Ok(
            from_list([
              #("model", json_string("approved")),
              #("role", json_string("assistant")),
              #(
                "content",
                object([
                  #("type", json_string("text")),
                  #("text", json_string("reviewed")),
                ]),
              ),
            ]),
          )
        })
      let selected =
        Sampling(
          ..plan,
          admission: Admission(..control, admit: fn(_, _) { Error(fault) }),
        )
      // Act
      let assert Ok(Withheld(Recorded(BudgetRefused(_)))) =
        sample_model(request, selected)
      let assert Error(_) = sample_model(request, selected)
      finish_fixture(script)
      let actual = load_script_events(events)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal([Closed([Exchange(input, Ok(response))])])
      |> or_fail_with(
        "Expected the negotiated callback to keep a budget refusal out of the provider",
      )
    }),
    it("keep an unreviewed provider receipt private", fn() {
      // Arrange
      let #(transport, _wire) = open_callbacks()
      let assert Ok(SamplingRequested(request)) = load_sampling(transport)
      let input =
        ModelRequest(
          ..model_input([UserMessage([UserText("Hello")])]),
          model: scripted_model(),
        )
      let attempt = ModelAttempt(AttemptId(nil), input)
      let fault = Invalid("Denied", cause(InvalidEnvelope))
      let events = new_subject()
      let response =
        create_text_reply(
          "private",
          message_id: "result",
          usage: Usage(1, 2, 3, 4, 1, 1),
        )
      let #(script, provider) =
        scenario([Exchange(input, Ok(response))], events, fn(_) {
          capabilities()
        })
      let control =
        Admission(
          fn(_) { Ok(Nil) },
          fn(_, _) { Ok([BudgetEntry("run", Reservation)]) },
          fn(_, _, _) { Ok(Nil) },
        )
      let plan =
        Sampling(fn(_) { Ok(attempt) }, provider, control, new_subject(), fn(_) {
          Ok(
            from_list([
              #("model", json_string("approved")),
              #("role", json_string("assistant")),
              #(
                "content",
                object([
                  #("type", json_string("text")),
                  #("text", json_string("reviewed")),
                ]),
              ),
            ]),
          )
        })
      let selected = Sampling(..plan, release: fn(_) { Error(fault) })
      // Act
      let assert Ok(Sampled(Recorded(ModelReceived(_, _)), Error(_))) =
        sample_model(request, selected)
      let assert Error(_) = sample_model(request, selected)
      finish_fixture(script)
      let actual = load_script_events(events)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal([Received(input), Closed([])])
      |> or_fail_with(
        "Expected the negotiated callback to keep an unreviewed provider receipt private",
      )
    }),
    it("send a reviewed response through its original connection", fn() {
      // Arrange
      let #(transport, wire) = open_callbacks()
      let assert Ok(SamplingRequested(request)) = load_sampling(transport)
      let input =
        ModelRequest(
          ..model_input([UserMessage([UserText("Hello")])]),
          model: scripted_model(),
        )
      let attempt = ModelAttempt(AttemptId(nil), input)
      let _fault = Invalid("Denied", cause(InvalidEnvelope))
      let events = new_subject()
      let response =
        create_text_reply(
          "private",
          message_id: "result",
          usage: Usage(1, 2, 3, 4, 1, 1),
        )
      let #(script, provider) =
        scenario([Exchange(input, Ok(response))], events, fn(_) {
          capabilities()
        })
      let control =
        Admission(
          fn(_) { Ok(Nil) },
          fn(_, _) { Ok([BudgetEntry("run", Reservation)]) },
          fn(_, _, _) { Ok(Nil) },
        )
      let plan =
        Sampling(fn(_) { Ok(attempt) }, provider, control, new_subject(), fn(_) {
          Ok(
            from_list([
              #("model", json_string("approved")),
              #("role", json_string("assistant")),
              #(
                "content",
                object([
                  #("type", json_string("text")),
                  #("text", json_string("reviewed")),
                ]),
              ),
            ]),
          )
        })
      let selected = plan
      // Act
      let assert Ok(Sampled(Recorded(ModelReceived(_, _)), Ok(Nil))) =
        sample_model(request, selected)
      let assert Error(_) = sample_model(request, selected)
      finish_fixture(script)
      let actual = load_script_events(events)
      let assert #(IntegerId(21), document) =
        read_document(receive_forever(wire))
      let assert Ok(expected) =
        parse_json(
          "{\"jsonrpc\":\"2.0\",\"id\":21,\"result\":{\"model\":\"approved\",\"role\":\"assistant\",\"content\":{\"type\":\"text\",\"text\":\"reviewed\"}}}",
          dynamic,
        )
      let assert Ok(decoded) = parse_json(document, dynamic)
      let assert True = decoded == expected
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal([Received(input), Closed([])])
      |> or_fail_with(
        "Expected the negotiated callback to send a reviewed response through its original connection",
      )
    }),
    it("send initialization before allowing a legacy decision", fn() {
      // Arrange
      let #(session, transport, wire) = open_legacy()
      let assert Ok(expected) =
        parse_json(
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{\"elicitation\":{}},\"clientInfo\":{\"name\":\"Harness\",\"version\":\"1.0\"}}}",
          dynamic,
        )
      // Act
      let pending = initialize_peer(session, build_client())
      let #(id, document) = read_document(receive_forever(wire))
      let assert Error(_) = load_question(transport)
      let assert Ok(decoded) = parse_json(document, dynamic)
      let actual = #(id, decoded, read_protocol(session))
      let _watch = pending
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        IntegerId(8),
        expected,
        Ok(Initializing(
          IntegerId(8),
          "2025-11-25",
          ElicitationModes(True, False),
        )),
      ))
      |> or_fail_with(
        "Expected the legacy connection to send initialization before allowing a legacy decision",
      )
    }),
    it("reuse the initialized session for a later ping", fn() {
      // Arrange
      let #(session, transport, wire) = open_initialized()
      // Act

      let #(_, notice) = read_document(receive_forever(wire))
      let pending = start_ping(session, IntegerId(9))
      let #(id, _) = read_document(receive_forever(wire))
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":9,\"result\":{}}",
        )
      let actual = #(notice, id, load_answer(pending), read_protocol(session))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}",
        IntegerId(9),
        Ok(new()),
        Ok(Legacy("2025-11-25", new(), ElicitationModes(True, False))),
      ))
      |> or_fail_with(
        "Expected the legacy connection to reuse the initialized session for a later ping",
      )
    }),
    it("return accept with content on the original peer request", fn() {
      // Arrange
      let #(session, transport, wire) = open_initialized()
      let _notice = receive_forever(wire)
      let assert Ok(ElicitationRequested(request, TextId("check"), _)) =
        load_question(transport)
      // Act

      let assert Ok(Nil) =
        answer_peer(
          request,
          Accept(Some(from_list([#("city", json_string("York"))]))),
        )
      let assert Error(_) = answer_peer(request, Decline)
      let assert Error(_) = load_question(transport)
      let assert Ok(Legacy(_, _, _)) = read_protocol(session)
      let actual = read_document(receive_forever(wire))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        TextId("check"),
        "{\"jsonrpc\":\"2.0\",\"id\":\"check\",\"result\":{\"action\":\"accept\",\"content\":{\"city\":\"York\"}}}",
      ))
      |> or_fail_with(
        "Expected the legacy connection to return accept with content on the original peer request",
      )
    }),
    it("return decline without content on the original peer request", fn() {
      // Arrange
      let #(session, transport, wire) = open_initialized()
      let _notice = receive_forever(wire)
      let assert Ok(ElicitationRequested(request, TextId("check"), _)) =
        load_question(transport)
      // Act

      let assert Ok(Nil) = answer_peer(request, Decline)
      let assert Error(_) = answer_peer(request, Decline)
      let assert Error(_) = load_question(transport)
      let assert Ok(Legacy(_, _, _)) = read_protocol(session)
      let actual = read_document(receive_forever(wire))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        TextId("check"),
        "{\"jsonrpc\":\"2.0\",\"id\":\"check\",\"result\":{\"action\":\"decline\"}}",
      ))
      |> or_fail_with(
        "Expected the legacy connection to return decline without content on the original peer request",
      )
    }),
    it("return cancel without content on the original peer request", fn() {
      // Arrange
      let #(session, transport, wire) = open_initialized()
      let _notice = receive_forever(wire)
      let assert Ok(ElicitationRequested(request, TextId("check"), _)) =
        load_question(transport)
      // Act

      let assert Ok(Nil) = answer_peer(request, Cancel)
      let assert Error(_) = answer_peer(request, Decline)
      let assert Error(_) = load_question(transport)
      let assert Ok(Legacy(_, _, _)) = read_protocol(session)
      let actual = read_document(receive_forever(wire))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        TextId("check"),
        "{\"jsonrpc\":\"2.0\",\"id\":\"check\",\"result\":{\"action\":\"cancel\"}}",
      ))
      |> or_fail_with(
        "Expected the legacy connection to return cancel without content on the original peer request",
      )
    }),
    it("withhold initialization after malformed data", fn() {
      // Arrange
      let #(session, transport, wire) = open_legacy()
      let pending = initialize_peer(session, build_client())
      let _sent = receive_forever(wire)
      // Act
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{}}",
        )
      let _answer = load_answer(pending)
      let assert Ok(InvalidInitialization(_)) = read_protocol(session)
      let actual = load_question(transport) |> is_error
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with(
        "Expected the legacy connection to withhold initialization after malformed data",
      )
    }),
    it("withhold initialization after an unsupported version", fn() {
      // Arrange
      let #(session, transport, wire) = open_legacy()
      let pending = initialize_peer(session, build_client())
      let _sent = receive_forever(wire)
      // Act
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"protocolVersion\":\"other\",\"serverInfo\":{\"name\":\"host\",\"version\":\"v\"},\"capabilities\":{}}}",
        )
      let _answer = load_answer(pending)
      let assert Ok(VersionRequired(["other"])) = read_protocol(session)
      let actual = load_question(transport) |> is_error
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with(
        "Expected the legacy connection to withhold initialization after an unsupported version",
      )
    }),
    it("withhold initialization after a remote error", fn() {
      // Arrange
      let #(session, transport, wire) = open_legacy()
      let pending = initialize_peer(session, build_client())
      let _sent = receive_forever(wire)
      // Act
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"error\":{\"code\":-32603,\"message\":\"failure\"}}",
        )
      let _answer = load_answer(pending)
      let assert Ok(Inconclusive) = read_protocol(session)
      let actual = load_question(transport) |> is_error
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with(
        "Expected the legacy connection to withhold initialization after a remote error",
      )
    }),
    it("reject a reused client identifier during initialization", fn() {
      // Arrange
      let #(session, transport, wire) = open_legacy()
      // Act
      let pending =
        initialize_peer(session, Discovery(..build_client(), id: IntegerId(7)))
      let assert Error(_) = load_answer(pending)
      let _wire = wire
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(LegacyHandshake))
      |> or_fail_with(
        "Expected the legacy connection to reject a reused client identifier during initialization",
      )
    }),
    it("refuse initialization on a modern connection", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("modern")
      let _wire = wire
      // Act
      let actual =
        initialize_peer(session, build_client()) |> load_answer |> is_error
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with(
        "Expected the legacy connection to refuse initialization on a modern connection",
      )
    }),
    it("keep initialization out of a negotiated modern session", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        probe_server(
          session,
          Discovery(IntegerId(7), "2026-07-28", "Harness", "1", new()),
        )
      let _sent = receive_forever(wire)
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"resultType\":\"complete\",\"supportedVersions\":[\"2026-07-28\"],\"capabilities\":{},\"ttlMs\":3000,\"cacheScope\":\"private\"}}",
        )
      let assert Ok(_) = load_answer(probe)
      // Act

      let assert Error(_) =
        load_answer(initialize_peer(session, build_client()))
      let actual = read_protocol(session)

      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Modern("2026-07-28", ["2026-07-28"])))
      |> or_fail_with(
        "Expected the legacy connection to keep initialization out of a negotiated modern session",
      )
    }),
    it("keep server replies separate from simultaneous outgoing requests", fn() {
      // Arrange
      let #(session, transport, wire) = open_initialized()
      let notice = receive_forever(wire)
      let pending = start_ping(session, TextId("check"))
      let outgoing = receive_forever(wire)
      let assert Ok(ElicitationRequested(request, _, _)) =
        load_question(transport)
      // Act

      let assert Ok(Nil) = answer_peer(request, Decline)
      let response = receive_forever(wire)
      let assert False = expects_reply(response)
      let assert False = expects_reply(notice)
      let assert True = expects_reply(outgoing)
      let http = build_fixture(Error(ConnectionLost))
      let assert Error(_) = send_request(notice, http)
      let assert Error(_) = send_request(response, http)
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":\"check\",\"result\":{}}",
        )
      let actual = load_answer(pending)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(new()))
      |> or_fail_with(
        "Expected the legacy connection to keep server replies separate from simultaneous outgoing requests",
      )
    }),
    it("keep browser acknowledgements free of form content", fn() {
      // Arrange
      let #(session, transport, wire) = open_legacy()
      let client =
        Discovery(
          ..build_client(),
          capabilities: from_list([
            #("elicitation", object([#("url", object([]))])),
          ]),
        )
      let pending = initialize_peer(session, client)
      let _init = receive_forever(wire)
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"protocolVersion\":\"2025-11-25\",\"serverInfo\":{\"name\":\"catalog\",\"version\":\"1\"},\"capabilities\":{}}}",
        )
      let assert Ok(_) = load_answer(pending)
      let _notice = receive_forever(wire)
      // Act

      let assert Error(_) = load_question(transport)
      let assert Ok(ElicitationRequested(request, _, _)) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":\"web\",\"method\":\"elicitation/create\",\"params\":{\"mode\":\"url\",\"message\":\"Sign in\",\"url\":\"https://example.org/login\",\"elicitationId\":\"ref\"}}",
        )
      let assert Error(_) = answer_peer(request, Accept(Some(new())))
      let assert Ok(Nil) = answer_peer(request, Accept(None))
      let actual = read_document(receive_forever(wire))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        TextId("web"),
        "{\"jsonrpc\":\"2.0\",\"id\":\"web\",\"result\":{\"action\":\"accept\"}}",
      ))
      |> or_fail_with(
        "Expected the legacy connection to keep browser acknowledgements free of form content",
      )
    }),
    it("reject form requests for absent capabilities", fn() {
      // Arrange
      let #(session, transport, wire) = open_legacy()
      let client = Discovery(..build_client(), capabilities: new())
      let pending = initialize_peer(session, client)
      let _init = receive_forever(wire)
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"protocolVersion\":\"2025-11-25\",\"serverInfo\":{\"name\":\"catalog\",\"version\":\"1\"},\"capabilities\":{}}}",
        )
      let assert Ok(_) = load_answer(pending)
      let _notice = receive_forever(wire)
      // Act
      let actual = load_question(transport) |> is_error
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with(
        "Expected the legacy connection to reject form requests for absent capabilities",
      )
    }),
    it("reject form requests for malformed capabilities", fn() {
      // Arrange
      let #(session, transport, wire) = open_legacy()
      let client =
        Discovery(
          ..build_client(),
          capabilities: from_list([#("elicitation", json_string("bad"))]),
        )
      let pending = initialize_peer(session, client)
      let _init = receive_forever(wire)
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"protocolVersion\":\"2025-11-25\",\"serverInfo\":{\"name\":\"catalog\",\"version\":\"1\"},\"capabilities\":{}}}",
        )
      let assert Ok(_) = load_answer(pending)
      let _notice = receive_forever(wire)
      // Act
      let actual = load_question(transport) |> is_error
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with(
        "Expected the legacy connection to reject form requests for malformed capabilities",
      )
    }),
    it("refuse unknown modes and incomplete requests", fn() {
      // Arrange
      let #(_session, transport, wire) = open_initialized()
      let _notice = receive_forever(wire)
      // Act
      let assert Error(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"elicitation/create\",\"params\":{\"mode\":\"custom\",\"message\":\"Hi\"}}",
        )
      let actual =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"elicitation/create\",\"params\":{\"message\":\"Hi\"}}",
        )
        |> is_error
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(True)
      |> or_fail_with(
        "Expected the legacy connection to refuse unknown modes and incomplete requests",
      )
    }),
    it(
      "encode the client and preferred protocol on the discovery request",
      fn() {
        // Arrange
        let #(session, transport, wire) = open_transport("catalog")
        let probe =
          Discovery(
            IntegerId(7),
            "2026-07-28",
            "Harness",
            "1.0",
            from_list([#("agent", json_string("host"))]),
          )
        let pending = probe_server(session, probe)
        // Act
        let actual = #(
          read_document(receive_forever(wire)),
          read_protocol(session),
        )
        close_transport(transport)
        let _closed = load_answer(pending)
        // Assert
        actual
        |> should
        |> be_equal(#(
          #(
            IntegerId(7),
            "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"server/discover\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientInfo\":{\"name\":\"Harness\",\"version\":\"1.0\"},\"io.modelcontextprotocol/clientCapabilities\":{\"agent\":\"host\"}}}}",
          ),
          Ok(Discovering(IntegerId(7), "2026-07-28")),
        ))
        |> or_fail_with(
          "Expected discovery to encode the client and preferred protocol on the discovery request",
        )
      },
    ),
    it("select a mutually supported version over stdio", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let _outgoing = receive_forever(wire)
      // Act
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"resultType\":\"complete\",\"supportedVersions\":[\"2026-07-28\",\"future\"],\"capabilities\":{\"tools\":{}},\"ttlMs\":3000,\"cacheScope\":\"private\",\"_meta\":{\"private\":\"private\"},\"instructions\":\"Private server input\"}}",
        )
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Modern("2026-07-28", ["2026-07-28", "future"])))
      |> or_fail_with(
        "Expected discovery to select a mutually supported version over stdio",
      )
    }),
    it("keep an unrecognized response property out of selection", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let _outgoing = receive_forever(wire)
      // Act
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"resultType\":\"complete\",\"supportedVersions\":[\"2026-07-28\",\"future\"],\"capabilities\":{\"tools\":{}},\"ttlMs\":3000,\"cacheScope\":\"private\",\"extra\":0}}",
        )
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Modern("2026-07-28", ["2026-07-28", "future"])))
      |> or_fail_with(
        "Expected discovery to keep an unrecognized response property out of selection",
      )
    }),
    it("preserve the full offer when the requested version is absent", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let _outgoing = receive_forever(wire)
      // Act
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"resultType\":\"complete\",\"supportedVersions\":[\"future\",\"past\"],\"capabilities\":{\"tools\":{}},\"ttlMs\":3000,\"cacheScope\":\"private\"}}",
        )
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(VersionRequired(["future", "past"])))
      |> or_fail_with(
        "Expected discovery to preserve the full offer when the requested version is absent",
      )
    }),
    it("recognize method not found before initialization", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let _outgoing = receive_forever(wire)
      // Act
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32601,\"message\":\"private failure\"}}",
        )
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(LegacyHandshake))
      |> or_fail_with(
        "Expected discovery to recognize method not found before initialization",
      )
    }),
    it("recognize a different pre-initialization error over stdio", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let _outgoing = receive_forever(wire)
      // Act
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32602,\"message\":\"private failure\"}}",
        )
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(LegacyHandshake))
      |> or_fail_with(
        "Expected discovery to recognize a different pre-initialization error over stdio",
      )
    }),
    it("keep the modern version offer on a version mismatch", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let _outgoing = receive_forever(wire)
      // Act
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32022,\"message\":\"private failure\",\"data\":{\"requested\":\"2026-07-28\",\"supported\":[\"future\",\"past\"]}}}",
        )
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(VersionRequired(["future", "past"])))
      |> or_fail_with(
        "Expected discovery to keep the modern version offer on a version mismatch",
      )
    }),
    it("avoid trusting an offer for a different request version", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let _outgoing = receive_forever(wire)
      // Act
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32022,\"message\":\"private failure\",\"data\":{\"requested\":\"other\",\"supported\":[\"future\",\"past\"]}}}",
        )
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(ModernRejected(-32_022)))
      |> or_fail_with(
        "Expected discovery to avoid trusting an offer for a different request version",
      )
    }),
    it("keep a malformed offer out of legacy negotiation", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let _outgoing = receive_forever(wire)
      // Act
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32022,\"message\":\"private failure\",\"data\":{\"requested\":\"2026-07-28\",\"supported\":0}}}",
        )
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(InvalidOffer([DecodeError("List", "Int", ["supported"])])))
      |> or_fail_with(
        "Expected discovery to keep a malformed offer out of legacy negotiation",
      )
    }),
    it("retain a modern capability rejection", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let _outgoing = receive_forever(wire)
      // Act
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32021,\"message\":\"private failure\"}}",
        )
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(ModernRejected(-32_021)))
      |> or_fail_with(
        "Expected discovery to retain a modern capability rejection",
      )
    }),
    it("refuse non-text supported versions", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let _outgoing = receive_forever(wire)
      // Act
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"resultType\":\"complete\",\"supportedVersions\":[\"2026-07-28\",2],\"capabilities\":{\"tools\":{}},\"ttlMs\":3000,\"cacheScope\":\"private\"}}",
        )
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          InvalidDiscovery([
            DecodeError("String", "Int", ["supportedVersions", "1"]),
          ]),
        ),
      )
      |> or_fail_with(
        "Expected discovery to refuse non-text supported versions",
      )
    }),
    it("refuse a different result type", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let _outgoing = receive_forever(wire)
      // Act
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"resultType\":\"other\",\"supportedVersions\":[\"2026-07-28\",\"future\"],\"capabilities\":{\"tools\":{}},\"ttlMs\":3000,\"cacheScope\":\"private\"}}",
        )
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Inconclusive))
      |> or_fail_with("Expected discovery to refuse a different result type")
    }),
    it("refuse a malformed capabilities object", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let _outgoing = receive_forever(wire)
      // Act
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"resultType\":\"complete\",\"supportedVersions\":[\"2026-07-28\",\"future\"],\"capabilities\":9,\"ttlMs\":3000,\"cacheScope\":\"private\"}}",
        )
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Ok(InvalidDiscovery([DecodeError("Dict", "Int", ["capabilities"])])),
      )
      |> or_fail_with(
        "Expected discovery to refuse a malformed capabilities object",
      )
    }),
    it("refuse a malformed cache declaration", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let _outgoing = receive_forever(wire)
      // Act
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"resultType\":\"complete\",\"supportedVersions\":[\"2026-07-28\",\"future\"],\"capabilities\":{\"tools\":{}},\"ttlMs\":3000,\"cacheScope\":\"other\"}}",
        )
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Inconclusive))
      |> or_fail_with(
        "Expected discovery to refuse a malformed cache declaration",
      )
    }),
    it("leave a probe pending on a method error for a different ID", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let _outgoing = receive_forever(wire)
      let ping = start_ping(session, TextId("7"))
      let _ping = receive_forever(wire)
      // Act
      let assert Ok(Matched(TextId("7"))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":\"7\",\"error\":{\"code\":-32601,\"message\":\"private failure\"}}",
        )
      let assert Error(_) = load_answer(ping)
      let current = read_protocol(session)
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"resultType\":\"complete\",\"supportedVersions\":[\"2026-07-28\",\"future\"],\"capabilities\":{\"tools\":{}},\"ttlMs\":3000,\"cacheScope\":\"private\"}}",
        )
      let assert Ok(_) = load_answer(pending)
      let actual = #(current, read_protocol(session))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Discovering(IntegerId(7), "2026-07-28")),
        Ok(Modern("2026-07-28", ["2026-07-28", "future"])),
      ))
      |> or_fail_with(
        "Expected discovery to leave a probe pending on a method error for a different ID",
      )
    }),
    it("isolate equal wire IDs on two connections to the same server", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let _outgoing = receive_forever(wire)
      let #(other, owner, requests) = open_transport("catalog")
      let second = probe_server(other, probe)
      let _written = receive_forever(requests)
      // Act
      let assert Ok(_) =
        accept_document(
          owner,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32601,\"message\":\"private failure\"}}",
        )
      let assert Error(_) = load_answer(second)
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"resultType\":\"complete\",\"supportedVersions\":[\"2026-07-28\",\"future\"],\"capabilities\":{\"tools\":{}},\"ttlMs\":3000,\"cacheScope\":\"private\"}}",
        )
      let assert Ok(_) = load_answer(pending)
      let actual = #(read_protocol(session), read_protocol(other))
      close_transport(owner)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(Modern("2026-07-28", ["2026-07-28", "future"])),
        Ok(LegacyHandshake),
      ))
      |> or_fail_with(
        "Expected discovery to isolate equal wire IDs on two connections to the same server",
      )
    }),
    it(
      "keep a completed selection across ordinary responses and competing probes",
      fn() {
        // Arrange
        let #(session, transport, wire) = open_transport("catalog")
        let probe =
          Discovery(
            IntegerId(7),
            "2026-07-28",
            "Harness",
            "1.0",
            from_list([#("agent", json_string("host"))]),
          )
        let pending = probe_server(session, probe)
        let _outgoing = receive_forever(wire)
        // Act
        let blocked =
          load_answer(probe_server(
            session,
            Discovery(..probe, id: IntegerId(8)),
          ))
        let assert Ok(_) =
          accept_document(
            transport,
            "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"resultType\":\"complete\",\"supportedVersions\":[\"2026-07-28\",\"future\"],\"capabilities\":{\"tools\":{}},\"ttlMs\":3000,\"cacheScope\":\"private\"}}",
          )
        let assert Ok(_) = load_answer(pending)
        let later =
          load_answer(probe_server(
            session,
            Discovery(..probe, id: IntegerId(9)),
          ))
        let ping = start_ping(session, IntegerId(8))
        let _ping = receive_forever(wire)
        let assert Ok(_) =
          accept_document(
            transport,
            "{\"jsonrpc\":\"2.0\",\"id\":8,\"error\":{\"code\":-32601,\"message\":\"private failure\"}}",
          )
        let assert Error(_) = load_answer(ping)
        let actual = #(blocked, later, read_protocol(session))
        close_transport(transport)
        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(Conflict(
            "MCP discovery already started",
            cause(DiscoveryConflict),
          )),
          Error(Conflict(
            "MCP discovery already started",
            cause(DiscoveryConflict),
          )),
          Ok(Modern("2026-07-28", ["2026-07-28", "future"])),
        ))
        |> or_fail_with(
          "Expected discovery to keep a completed selection across ordinary responses and competing probes",
        )
      },
    ),
    it("preserve the original caller when discovery reuses an ID", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let ping = start_ping(session, IntegerId(7))
      let _outgoing = receive_forever(wire)
      // Act
      let duplicate =
        load_answer(probe_server(
          session,
          Discovery(
            IntegerId(7),
            "2026-07-28",
            "Harness",
            "1.0",
            from_list([#("agent", json_string("host"))]),
          ),
        ))
      let assert Ok(_) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32601,\"message\":\"private failure\"}}",
        )
      let assert Error(_) = load_answer(ping)
      let actual = #(duplicate, read_protocol(session))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Conflict(
          "MCP request ID reused",
          cause(ReusedRequest(IntegerId(7))),
        )),
        Ok(Undiscovered),
      ))
      |> or_fail_with(
        "Expected discovery to preserve the original caller when discovery reuses an ID",
      )
    }),
    it("report a closed pipe separately from a legacy response", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let _outgoing = receive_forever(wire)
      // Act
      close_transport(transport)
      let actual = #(load_answer(pending), read_protocol(session))
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Unavailable("MCP connection closed", cause(ConnectionLost))),
        Error(Unavailable("MCP connection closed", cause(ConnectionLost))),
      ))
      |> or_fail_with(
        "Expected discovery to report a closed pipe separately from a legacy response",
      )
    }),
    it("select the modern version on the matching HTTP response", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(200, "application/json", [
              Ok(<<
                "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"resultType\":\"complete\",\"supportedVersions\":[\"2026-07-28\",\"future\"],\"capabilities\":{\"tools\":{}},\"ttlMs\":0.5,\"cacheScope\":\"public\"}}":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let _sent = send_request(outgoing, http)
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Modern("2026-07-28", ["2026-07-28", "future"])))
      |> or_fail_with(
        "Expected discovery to select the modern version on the matching HTTP response",
      )
    }),
    it("recognize an empty HTTP bad request from a legacy server", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let outgoing = receive_forever(wire)
      let http = build_fixture(Ok(HttpResponse(400, "", [])))
      // Act
      let _sent = send_request(outgoing, http)
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(LegacyHandshake))
      |> or_fail_with(
        "Expected discovery to recognize an empty HTTP bad request from a legacy server",
      )
    }),
    it("recognize a non-RPC legacy error body", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(400, "application/json", [
              Ok(<<"{\"error\":\"Not initialized\"}":utf8>>),
            ]),
          ),
        )
      // Act
      let _sent = send_request(outgoing, http)
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(LegacyHandshake))
      |> or_fail_with(
        "Expected discovery to recognize a non-RPC legacy error body",
      )
    }),
    it("recognize a plain HTTP bad request after reading its body", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(HttpResponse(400, "text/plain", [Ok(<<"initialize first":utf8>>)])),
        )
      // Act
      let _sent = send_request(outgoing, http)
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(LegacyHandshake))
      |> or_fail_with(
        "Expected discovery to recognize a plain HTTP bad request after reading its body",
      )
    }),
    it("inspect a version offer even without a JSON response header", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(400, "", [
              Ok(<<
                "{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32022,\"message\":\"private failure\",\"data\":{\"requested\":\"2026-07-28\",\"supported\":[\"future\",\"past\"]}}}":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let _sent = send_request(outgoing, http)
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(VersionRequired(["future", "past"])))
      |> or_fail_with(
        "Expected discovery to inspect a version offer even without a JSON response header",
      )
    }),
    it("recognize a legacy HTTP bad request with a method error", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(400, "application/json", [
              Ok(<<
                "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32601,\"message\":\"private failure\"}}":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let _sent = send_request(outgoing, http)
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(LegacyHandshake))
      |> or_fail_with(
        "Expected discovery to recognize a legacy HTTP bad request with a method error",
      )
    }),
    it("preserve a header mismatch on a modern server", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(400, "application/json", [
              Ok(<<
                "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32020,\"message\":\"private failure\"}}":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let _sent = send_request(outgoing, http)
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(ModernRejected(-32_020)))
      |> or_fail_with(
        "Expected discovery to preserve a header mismatch on a modern server",
      )
    }),
    it("keep a modern error on a successful HTTP transport", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(200, "application/json", [
              Ok(<<
                "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32021,\"message\":\"private failure\"}}":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let _sent = send_request(outgoing, http)
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(ModernRejected(-32_021)))
      |> or_fail_with(
        "Expected discovery to keep a modern error on a successful HTTP transport",
      )
    }),
    it(
      "refuse to downgrade on method failure outside an HTTP bad request",
      fn() {
        // Arrange
        let #(session, transport, wire) = open_transport("catalog")
        let probe =
          Discovery(
            IntegerId(7),
            "2026-07-28",
            "Harness",
            "1.0",
            from_list([#("agent", json_string("host"))]),
          )
        let pending = probe_server(session, probe)
        let outgoing = receive_forever(wire)
        let http =
          build_fixture(
            Ok(
              HttpResponse(404, "application/json", [
                Ok(<<
                  "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32601,\"message\":\"private failure\"}}":utf8,
                >>),
              ]),
            ),
          )
        // Act
        let _sent = send_request(outgoing, http)
        let _raw = load_answer(pending)
        let actual = read_protocol(session)
        close_transport(transport)
        // Assert
        actual
        |> should
        |> be_equal(Ok(Inconclusive))
        |> or_fail_with(
          "Expected discovery to refuse to downgrade on method failure outside an HTTP bad request",
        )
      },
    ),
    it("refuse to downgrade on an authorization challenge", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let outgoing = receive_forever(wire)
      let http = build_fixture(Ok(HttpResponse(401, "", [])))
      // Act
      let _sent = send_request(outgoing, http)
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Inconclusive))
      |> or_fail_with(
        "Expected discovery to refuse to downgrade on an authorization challenge",
      )
    }),
    it("refuse to downgrade on an HTTP response for the wrong request", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(400, "application/json", [
              Ok(<<
                "{\"jsonrpc\":\"2.0\",\"id\":8,\"error\":{\"code\":-32601,\"message\":\"private failure\"}}":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let _sent = send_request(outgoing, http)
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Inconclusive))
      |> or_fail_with(
        "Expected discovery to refuse to downgrade on an HTTP response for the wrong request",
      )
    }),
    it("leave the era unresolved on a successful HTTP method error", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(200, "application/json", [
              Ok(<<
                "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32601,\"message\":\"private failure\"}}":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let _sent = send_request(outgoing, http)
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Inconclusive))
      |> or_fail_with(
        "Expected discovery to leave the era unresolved on a successful HTTP method error",
      )
    }),
    it("refuse a malformed JSON-RPC version in an HTTP error", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(400, "application/json", [
              Ok(<<
                "{\"jsonrpc\":false,\"id\":7,\"error\":{\"code\":-32601,\"message\":\"private\"}}":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let _sent = send_request(outgoing, http)
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Inconclusive))
      |> or_fail_with(
        "Expected discovery to refuse a malformed JSON-RPC version in an HTTP error",
      )
    }),
    it("reject a repeated member in an HTTP failure", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(400, "application/json", [
              Ok(<<
                "{\"jsonrpc\":\"2.0\",\"id\":7,\"id\":7,\"error\":{\"code\":-32601,\"message\":\"private\"}}":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let _sent = send_request(outgoing, http)
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Inconclusive))
      |> or_fail_with(
        "Expected discovery to reject a repeated member in an HTTP failure",
      )
    }),
    it("leave a failed sender distinct from a server rejection", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let outgoing = receive_forever(wire)
      let http = build_fixture(Error(RejectedPost(400, InvalidDocument)))
      // Act
      let _sent = send_request(outgoing, http)
      let _raw = load_answer(pending)
      let actual = read_protocol(session)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Inconclusive))
      |> or_fail_with(
        "Expected discovery to leave a failed sender distinct from a server rejection",
      )
    }),
    it("preserve a genuine transport error without initializing", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let outgoing = receive_forever(wire)
      let http = build_fixture(Error(PostFailed(string("offline"))))
      // Act
      let _sent = send_request(outgoing, http)
      let actual = #(load_answer(pending), read_protocol(session))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Failed(
          "MCP transport failed",
          cause(PostFailed(string("offline"))),
        )),
        Ok(Inconclusive),
      ))
      |> or_fail_with(
        "Expected discovery to preserve a genuine transport error without initializing",
      )
    }),
    it("distinguish a failed HTTP body read from an empty rejection", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(HttpResponse(400, "text/plain", [Error(ConnectionLost)])),
        )
      // Act
      let _sent = send_request(outgoing, http)
      let actual = #(load_answer(pending), read_protocol(session))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Failed(
          "MCP HTTP request rejected",
          cause(RejectedPost(400, ConnectionLost)),
        )),
        Ok(Inconclusive),
      ))
      |> or_fail_with(
        "Expected discovery to distinguish a failed HTTP body read from an empty rejection",
      )
    }),
    it("resolve a lost discovery exchange without selecting legacy", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let probe =
        Discovery(
          IntegerId(7),
          "2026-07-28",
          "Harness",
          "1.0",
          from_list([#("agent", json_string("host"))]),
        )
      let pending = probe_server(session, probe)
      let outgoing = receive_forever(wire)
      let ready = new_subject()
      let worker = spawn_unlinked(fn() { run_blocked_post(outgoing, ready) })
      let _started = receive_forever(ready)
      // Act
      kill(worker)
      let actual = #(load_answer(pending), read_protocol(session))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Unavailable(
          "MCP exchange interrupted",
          cause(PostInterrupted(IntegerId(7))),
        )),
        Ok(Inconclusive),
      ))
      |> or_fail_with(
        "Expected discovery to resolve a lost discovery exchange without selecting legacy",
      )
    }),
    it("encode an integer request without inventing parameters", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(0))
      // Act
      let actual = read_document(receive_forever(wire))
      close_transport(transport)
      let _closed = load_answer(pending)
      // Assert
      actual
      |> should
      |> be_equal(#(
        IntegerId(0),
        "{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":\"ping\"}",
      ))
      |> or_fail_with(
        "Expected the connection to encode an integer request without inventing parameters",
      )
    }),
    it(
      "encode text IDs and a method parameter without changing the caller value",
      fn() {
        // Arrange
        let #(session, transport, wire) = open_transport("catalog")
        let call =
          Call(
            TextId("révision"),
            "tools/call",
            Some(from_list([#("name", json_string("lookup"))])),
          )
        let pending = start_request(session, call)
        // Act
        let actual = read_document(receive_forever(wire))
        close_transport(transport)
        let _closed = load_answer(pending)
        // Assert
        actual
        |> should
        |> be_equal(#(
          TextId("révision"),
          "{\"jsonrpc\":\"2.0\",\"id\":\"révision\",\"method\":\"tools/call\",\"params\":{\"name\":\"lookup\"}}",
        ))
        |> or_fail_with(
          "Expected the connection to encode text IDs and a method parameter without changing the caller value",
        )
      },
    ),
    it(
      "deliver reversed replies to separate processes for text and numeric IDs",
      fn() {
        // Arrange
        let #(session, transport, wire) = open_transport("catalog")
        let one = new_subject()
        let two = new_subject()
        let _caller = spawn(fn() { run_caller(session, IntegerId(7), one) })
        let assert #(IntegerId(7), _) = read_document(receive_forever(wire))
        let _other = spawn(fn() { run_caller(session, TextId("7"), two) })
        let assert #(TextId("7"), _) = read_document(receive_forever(wire))
        // Act
        let assert Ok(Matched(TextId("7"))) =
          accept_document(
            transport,
            "{\"jsonrpc\":\"2.0\",\"id\":\"7\",\"result\":{\"value\":\"second\"}}",
          )
        let assert Ok(Matched(IntegerId(7))) =
          accept_document(
            transport,
            "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"value\":12}}",
          )
        let actual = #(receive_forever(one), receive_forever(two))
        close_transport(transport)
        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok(from_list([#("value", int(12))])),
          Ok(from_list([#("value", string("second"))])),
        ))
        |> or_fail_with(
          "Expected the connection to deliver reversed replies to separate processes for text and numeric IDs",
        )
      },
    ),
    it(
      "keep a peer request with the same ID separate from the client request",
      fn() {
        // Arrange
        let #(session, transport, wire) = open_transport("catalog")
        let first = start_ping(session, IntegerId(7))
        let _sent = receive_forever(wire)
        // Act
        let actual =
          accept_document(
            transport,
            "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"ping\",\"params\":{\"k\":1}}",
          )
        let assert Ok(Matched(IntegerId(7))) =
          accept_document(
            transport,
            "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}",
          )
        let assert Ok(_) = load_answer(first)
        close_transport(transport)
        // Assert
        actual
        |> should
        |> be_equal(
          Ok(PeerRequest(
            IntegerId(7),
            "ping",
            Some(from_list([#("k", int(1))])),
          )),
        )
        |> or_fail_with(
          "Expected the connection to keep a peer request with the same ID separate from the client request",
        )
      },
    ),
    it("recognize a notification with no ID or parameters", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/ready\"}",
        )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Notification("notifications/ready", None)))
      |> or_fail_with(
        "Expected the connection to recognize a notification with no ID or parameters",
      )
    }),
    it(
      "preserve structured remote failure details only in the private cause",
      fn() {
        // Arrange
        let #(session, transport, wire) = open_transport("catalog")
        let first = start_ping(session, IntegerId(7))
        let _sent = receive_forever(wire)
        // Act
        let assert Ok(Matched(IntegerId(7))) =
          accept_document(
            transport,
            "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32001,\"message\":\"sensitive\",\"data\":\"private\"}}",
          )
        let actual = load_answer(first)
        close_transport(transport)
        // Assert
        actual
        |> should
        |> be_equal(
          Error(Failed(
            "MCP server returned an error",
            cause(RemoteFailure(
              Some(IntegerId(7)),
              -32_001,
              "sensitive",
              Some(string("private")),
            )),
          )),
        )
        |> or_fail_with(
          "Expected the connection to preserve structured remote failure details only in the private cause",
        )
      },
    ),
    it("report an unaddressed error without routing it to a caller", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32700,\"message\":\"parse\"}}",
        )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "MCP server returned an error",
          cause(RemoteFailure(None, -32_700, "parse", None)),
        )),
      )
      |> or_fail_with(
        "Expected the connection to report an unaddressed error without routing it to a caller",
      )
    }),
    it("leave a request intact after an error with an unreadable ID", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let first = start_ping(session, IntegerId(7))
      let _sent = receive_forever(wire)
      // Act
      let assert Error(Failed(_, _)) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"parse\"}}",
        )
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}",
        )
      let actual = load_answer(first)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(new()))
      |> or_fail_with(
        "Expected the connection to leave a request intact after an error with an unreadable ID",
      )
    }),
    it("keep the original caller after a duplicate submission", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let first = start_ping(session, IntegerId(7))
      let _sent = receive_forever(wire)
      // Act
      let actual = load_answer(start_ping(session, IntegerId(7)))
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}",
        )
      let assert Ok(_) = load_answer(first)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "MCP request ID reused",
          cause(ReusedRequest(IntegerId(7))),
        )),
      )
      |> or_fail_with(
        "Expected the connection to keep the original caller after a duplicate submission",
      )
    }),
    it("refuse reuse of a completed ID on this session", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let first = start_ping(session, IntegerId(7))
      let _sent = receive_forever(wire)
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}",
        )
      let assert Ok(_) = load_answer(first)
      // Act
      let actual = load_answer(start_ping(session, IntegerId(7)))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "MCP request ID reused",
          cause(ReusedRequest(IntegerId(7))),
        )),
      )
      |> or_fail_with(
        "Expected the connection to refuse reuse of a completed ID on this session",
      )
    }),
    it("reject a second reply for an already completed ID", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let first = start_ping(session, IntegerId(7))
      let _sent = receive_forever(wire)
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}",
        )
      let assert Ok(_) = load_answer(first)
      // Act
      let actual =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}",
        )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(NotFound(
          "MCP request unavailable",
          cause(UnmatchedResponse(IntegerId(7))),
        )),
      )
      |> or_fail_with(
        "Expected the connection to reject a second reply for an already completed ID",
      )
    }),
    it("reject an unsolicited remote error", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":\"unknown\",\"error\":{\"code\":-32001,\"message\":\"sensitive\",\"data\":\"private\"}}",
        )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(NotFound(
          "MCP request unavailable",
          cause(UnmatchedResponse(TextId("unknown"))),
        )),
      )
      |> or_fail_with(
        "Expected the connection to reject an unsolicited remote error",
      )
    }),
    it("isolate a pending caller from wrong IDs and malformed responses", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let first = start_ping(session, IntegerId(7))
      let _sent = receive_forever(wire)
      // Act
      let assert Error(NotFound(_, _)) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":\"7\",\"result\":{}}",
        )
      let assert Error(Invalid(_, _)) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{},\"error\":{}}",
        )
      let assert Error(Invalid(_, _)) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"id\":9,\"result\":{}}",
        )
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}",
        )
      let actual = load_answer(first)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Ok(new()))
      |> or_fail_with(
        "Expected the connection to isolate a pending caller from wrong IDs and malformed responses",
      )
    }),
    it("refuse to cross delivery between two connections", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let first = start_ping(session, IntegerId(7))
      let _sent = receive_forever(wire)
      let #(_client, other, _outgoing) = open_transport("catalog")
      // Act
      let actual =
        accept_document(other, "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}")
      close_transport(other)
      let assert Ok(Matched(IntegerId(7))) =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}",
        )
      let assert Ok(_) = load_answer(first)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(NotFound(
          "MCP request unavailable",
          cause(UnmatchedResponse(IntegerId(7))),
        )),
      )
      |> or_fail_with(
        "Expected the connection to refuse to cross delivery between two connections",
      )
    }),
    it("wake every pending caller on transport closure", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let first = start_ping(session, IntegerId(7))
      let _sent = receive_forever(wire)
      let second = start_ping(session, TextId("other"))
      let _next = receive_forever(wire)
      // Act
      close_transport(transport)
      let actual = #(load_answer(first), load_answer(second))
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Unavailable("MCP connection closed", cause(ConnectionLost))),
        Error(Unavailable("MCP connection closed", cause(ConnectionLost))),
      ))
      |> or_fail_with(
        "Expected the connection to wake every pending caller on transport closure",
      )
    }),
    it("close outstanding work when the owner disappears", fn() {
      // Arrange
      let ready = new_subject()
      let _transport = spawn(fn() { run_transport(ready) })
      let session = receive_forever(ready)
      let pending = start_ping(session, TextId("worker"))
      // Act
      let actual = load_answer(pending)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Unavailable("MCP connection closed", cause(ConnectionLost))),
      )
      |> or_fail_with(
        "Expected the connection to close outstanding work when the owner disappears",
      )
    }),
    it("report submissions made after disconnection", fn() {
      // Arrange
      let #(session, transport, _wire) = open_transport("catalog")
      close_transport(transport)
      // Act
      let actual = load_answer(start_ping(session, IntegerId(7)))
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Unavailable("MCP connection closed", cause(ConnectionLost))),
      )
      |> or_fail_with(
        "Expected the connection to report submissions made after disconnection",
      )
    }),
    it("report input on a closed session", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      close_transport(transport)
      // Act
      let actual =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}",
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Unavailable("MCP connection closed", cause(ConnectionLost))),
      )
      |> or_fail_with(
        "Expected the connection to report input on a closed session",
      )
    }),
    it("refuse a document without a version", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual = accept_document(transport, "{}")
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid MCP message",
          cause(InvalidPacket([DecodeError("Field", "Nothing", ["jsonrpc"])])),
        )),
      )
      |> or_fail_with(
        "Expected the connection to refuse a document without a version",
      )
    }),
    it("refuse unfinished JSON", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual = accept_document(transport, "{")
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Error(Invalid("Invalid MCP message", cause(InvalidDocument))))
      |> or_fail_with("Expected the connection to refuse unfinished JSON")
    }),
    it("refuse a non-JSON character", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual = accept_document(transport, "!")
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Error(Invalid("Invalid MCP message", cause(InvalidDocument))))
      |> or_fail_with("Expected the connection to refuse a non-JSON character")
    }),
    it("refuse malformed escape sequences", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual = accept_document(transport, "{\"broken\":\"\\uqqqq\"}")
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Error(Invalid("Invalid MCP message", cause(InvalidDocument))))
      |> or_fail_with(
        "Expected the connection to refuse malformed escape sequences",
      )
    }),
    it("reject a second document on one frame", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual = accept_document(transport, "{}{}")
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Error(Invalid("Invalid MCP message", cause(InvalidDocument))))
      |> or_fail_with(
        "Expected the connection to reject a second document on one frame",
      )
    }),
    it("detect escaped duplicates before lookup", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"\\u0069d\":3,\"result\":{}}",
        )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Error(Invalid("Invalid MCP message", cause(RepeatedMember))))
      |> or_fail_with(
        "Expected the connection to detect escaped duplicates before lookup",
      )
    }),
    it("detect a duplicate inside a result", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"v\":1,\"v\":2}}",
        )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Error(Invalid("Invalid MCP message", cause(RepeatedMember))))
      |> or_fail_with(
        "Expected the connection to detect a duplicate inside a result",
      )
    }),
    it("require the exact RPC version", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual =
        accept_document(transport, "{\"jsonrpc\":\"1.0\",\"method\":\"ping\"}")
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Error(Invalid("Invalid MCP message", cause(InvalidEnvelope))))
      |> or_fail_with(
        "Expected the connection to require the exact RPC version",
      )
    }),
    it("refuse a method paired with a result", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"ping\",\"result\":{}}",
        )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Error(Invalid("Invalid MCP message", cause(InvalidEnvelope))))
      |> or_fail_with(
        "Expected the connection to refuse a method paired with a result",
      )
    }),
    it("refuse a result with parameters", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{},\"params\":{}}",
        )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Error(Invalid("Invalid MCP message", cause(InvalidEnvelope))))
      |> or_fail_with(
        "Expected the connection to refuse a result with parameters",
      )
    }),
    it("refuse a reply with no outcome", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual = accept_document(transport, "{\"jsonrpc\":\"2.0\",\"id\":7}")
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(Error(Invalid("Invalid MCP message", cause(InvalidEnvelope))))
      |> or_fail_with(
        "Expected the connection to refuse a reply with no outcome",
      )
    }),
    it("require a request ID of the declared wire type", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":true,\"method\":\"ping\"}",
        )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid MCP message",
          cause(InvalidPacket([DecodeError("Int", "Bool", ["id"])])),
        )),
      )
      |> or_fail_with(
        "Expected the connection to require a request ID of the declared wire type",
      )
    }),
    it("reject a null request ID", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":null,\"method\":\"ping\"}",
        )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid MCP message",
          cause(InvalidPacket([DecodeError("Int", "Nil", ["id"])])),
        )),
      )
      |> or_fail_with("Expected the connection to reject a null request ID")
    }),
    it("reject a fractional response ID", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7.1,\"result\":{}}",
        )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid MCP message",
          cause(InvalidPacket([DecodeError("Int", "Float", ["id"])])),
        )),
      )
      |> or_fail_with(
        "Expected the connection to reject a fractional response ID",
      )
    }),
    it("reject a list where a result object is required", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":[]}",
        )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid MCP message",
          cause(InvalidPacket([DecodeError("Dict", "List", ["result"])])),
        )),
      )
      |> or_fail_with(
        "Expected the connection to reject a list where a result object is required",
      )
    }),
    it("require a result ID", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual =
        accept_document(transport, "{\"jsonrpc\":\"2.0\",\"result\":{}}")
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid MCP message",
          cause(InvalidPacket([DecodeError("Field", "Nothing", ["id"])])),
        )),
      )
      |> or_fail_with("Expected the connection to require a result ID")
    }),
    it("refuse a string error code", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":\"1\",\"message\":\"no\"}}",
        )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid MCP message",
          cause(
            InvalidPacket([DecodeError("Int", "String", ["error", "code"])]),
          ),
        )),
      )
      |> or_fail_with("Expected the connection to refuse a string error code")
    }),
    it("reject a null parameter object", fn() {
      // Arrange
      let #(_session, transport, _wire) = open_transport("catalog")
      // Act
      let actual =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"method\":\"ping\",\"params\":null}",
        )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid MCP message",
          cause(InvalidPacket([DecodeError("Dict", "Nil", ["params"])])),
        )),
      )
      |> or_fail_with(
        "Expected the connection to reject a null parameter object",
      )
    }),
    it("post a single request document advertising both response types", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let sent = new_subject()
      let http =
        HttpTransport(
          fn(request) {
            send(sent, request)
            Ok(
              HttpResponse(200, "application/json", [
                Ok(<<
                  "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"data\":\"réussi\"}}":utf8,
                >>),
              ]),
            )
          },
          load_chunk,
          fn(_) { Nil },
        )
      // Act
      let assert Ok(Nil) = send_request(outgoing, http)
      let actual = #(receive_forever(sent), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Post(
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"ping\"}",
          "application/json",
          "application/json, text/event-stream",
        ),
        Ok(from_list([#("data", string("réussi"))])),
      ))
      |> or_fail_with(
        "Expected the HTTP adapter to post a single request document advertising both response types",
      )
    }),
    it("decode a JSON reply across a split UTF-8 character", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(200, "Application/JSON; charset=utf-8", [
              Ok(<<
                "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"data\":\"r":utf8,
                195,
              >>),
              Ok(<<169, "ussi\"}}":utf8>>),
            ]),
          ),
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(Nil), Ok(from_list([#("data", string("réussi"))]))))
      |> or_fail_with(
        "Expected the HTTP adapter to decode a JSON reply across a split UTF-8 character",
      )
    }),
    it("finish a streamed reply before a subsequent disconnect", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(200, "text/event-stream", [
              Ok(<<
                "data: {\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"data\":\"r":utf8,
                195,
              >>),
              Ok(<<169, "ussi\"}}\n\n":utf8>>),
              Error(PostFailed(string("reset"))),
            ]),
          ),
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(Nil), Ok(from_list([#("data", string("réussi"))]))))
      |> or_fail_with(
        "Expected the HTTP adapter to finish a streamed reply before a subsequent disconnect",
      )
    }),
    it("settle a terminal event before malformed bytes in the same chunk", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(200, "text/event-stream", [
              Ok(<<
                "data: {\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"data\":\"réussi\"}}\n\n":utf8,
                255,
                10,
              >>),
            ]),
          ),
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(Nil), Ok(from_list([#("data", string("réussi"))]))))
      |> or_fail_with(
        "Expected the HTTP adapter to settle a terminal event before malformed bytes in the same chunk",
      )
    }),
    it(
      "bind progress and priming events to the exchange before the final reply",
      fn() {
        // Arrange
        let #(session, transport, wire) = open_transport("catalog")
        let pending = start_ping(session, IntegerId(7))
        let outgoing = receive_forever(wire)
        let observed = new_subject()
        let http =
          HttpTransport(
            fn(_) {
              Ok(
                HttpResponse(200, "Text/Event-Stream; charset=utf-8", [
                  Ok(<<": heartbeat\r\nid: initial\r\ndata:\r\n\r":utf8>>),
                  Ok(<<
                    "\nid: step\r\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\",\"params\":{\"progress\":4}}\r\n\r\ndata: {\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"data\":\"réussi\"}}\n\n":utf8,
                  >>),
                ]),
              )
            },
            load_chunk,
            send(observed, _),
          )
        // Act
        let assert Ok(Nil) = send_request(outgoing, http)
        let actual = #(
          receive_forever(observed),
          receive_forever(observed),
          load_answer(pending),
        )
        close_transport(transport)
        // Assert
        actual
        |> should
        |> be_equal(#(
          Primed(IntegerId(7), "initial"),
          PostNotice(
            IntegerId(7),
            "step",
            "notifications/progress",
            Some(from_list([#("progress", int(4))])),
          ),
          Ok(from_list([#("data", string("réussi"))])),
        ))
        |> or_fail_with(
          "Expected the HTTP adapter to bind progress and priming events to the exchange before the final reply",
        )
      },
    ),
    it(
      "keep the other request alive after a foreign response on a JSON document",
      fn() {
        // Arrange
        let #(session, transport, wire) = open_transport("catalog")
        let pending = start_ping(session, IntegerId(7))
        let outgoing = receive_forever(wire)
        let other = start_ping(session, TextId("7"))
        let second = receive_forever(wire)
        let http =
          build_fixture(
            Ok(
              HttpResponse(200, "application/json", [
                Ok(<<
                  "{\"jsonrpc\":\"2.0\",\"id\":\"7\",\"result\":{\"data\":\"other\"}}":utf8,
                >>),
              ]),
            ),
          )
        // Act
        let first = send_request(outgoing, http)
        let assert Ok(Nil) =
          send_request(
            second,
            build_fixture(
              Ok(
                HttpResponse(200, "application/json", [
                  Ok(<<
                    "{\"jsonrpc\":\"2.0\",\"id\":\"7\",\"result\":{\"data\":\"other\"}}":utf8,
                  >>),
                ]),
              ),
            ),
          )
        let actual = #(first, load_answer(pending), load_answer(other))
        close_transport(transport)
        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(Conflict(
            "MCP response ID changed",
            cause(WrongResponse(IntegerId(7), TextId("7"))),
          )),
          Error(Conflict(
            "MCP response ID changed",
            cause(WrongResponse(IntegerId(7), TextId("7"))),
          )),
          Ok(from_list([#("data", string("other"))])),
        ))
        |> or_fail_with(
          "Expected the HTTP adapter to keep the other request alive after a foreign response on a JSON document",
        )
      },
    ),
    it(
      "keep the other request alive after a foreign response on an event stream",
      fn() {
        // Arrange
        let #(session, transport, wire) = open_transport("catalog")
        let pending = start_ping(session, IntegerId(7))
        let outgoing = receive_forever(wire)
        let other = start_ping(session, TextId("7"))
        let second = receive_forever(wire)
        let http =
          build_fixture(
            Ok(
              HttpResponse(200, "text/event-stream", [
                Ok(<<
                  "data: {\"jsonrpc\":\"2.0\",\"id\":\"7\",\"result\":{\"data\":\"other\"}}\n\n":utf8,
                >>),
              ]),
            ),
          )
        // Act
        let first = send_request(outgoing, http)
        let assert Ok(Nil) =
          send_request(
            second,
            build_fixture(
              Ok(
                HttpResponse(200, "application/json", [
                  Ok(<<
                    "{\"jsonrpc\":\"2.0\",\"id\":\"7\",\"result\":{\"data\":\"other\"}}":utf8,
                  >>),
                ]),
              ),
            ),
          )
        let actual = #(first, load_answer(pending), load_answer(other))
        close_transport(transport)
        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(Conflict(
            "MCP response ID changed",
            cause(WrongResponse(IntegerId(7), TextId("7"))),
          )),
          Error(Conflict(
            "MCP response ID changed",
            cause(WrongResponse(IntegerId(7), TextId("7"))),
          )),
          Ok(from_list([#("data", string("other"))])),
        ))
        |> or_fail_with(
          "Expected the HTTP adapter to keep the other request alive after a foreign response on an event stream",
        )
      },
    ),
    it("reject an ambiguous duplicate ID", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(200, "application/json", [
              Ok(<<
                "{\"jsonrpc\":\"2.0\",\"id\":7,\"id\":7,\"result\":{}}":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Invalid("Invalid MCP message", cause(RepeatedMember))),
        Error(Invalid("Invalid MCP message", cause(RepeatedMember))),
      ))
      |> or_fail_with(
        "Expected the HTTP adapter to reject an ambiguous duplicate ID",
      )
    }),
    it("reject an invalid UTF-8 JSON document", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(Ok(HttpResponse(200, "application/json", [Ok(<<255>>)])))
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Invalid("Invalid MCP message", cause(InvalidDocument))),
        Error(Invalid("Invalid MCP message", cause(InvalidDocument))),
      ))
      |> or_fail_with(
        "Expected the HTTP adapter to reject an invalid UTF-8 JSON document",
      )
    }),
    it("fail a malformed event before another event can settle the call", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(200, "text/event-stream", [
              Ok(<<
                "data: {\n\ndata: {\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"data\":\"réussi\"}}\n\n":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Invalid("Invalid MCP message", cause(InvalidDocument))),
        Error(Invalid("Invalid MCP message", cause(InvalidDocument))),
      ))
      |> or_fail_with(
        "Expected the HTTP adapter to fail a malformed event before another event can settle the call",
      )
    }),
    it("refuse an independent server request on the response stream", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(200, "text/event-stream", [
              Ok(<<
                "data: {\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"ping\"}\n\n":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Invalid("Invalid MCP message", cause(InvalidEnvelope))),
        Error(Invalid("Invalid MCP message", cause(InvalidEnvelope))),
      ))
      |> or_fail_with(
        "Expected the HTTP adapter to refuse an independent server request on the response stream",
      )
    }),
    it("refuse a notification in place of a JSON reply", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(200, "application/json", [
              Ok(<<
                "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\",\"params\":{\"progress\":4}}":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Invalid("Invalid MCP message", cause(InvalidEnvelope))),
        Error(Invalid("Invalid MCP message", cause(InvalidEnvelope))),
      ))
      |> or_fail_with(
        "Expected the HTTP adapter to refuse a notification in place of a JSON reply",
      )
    }),
    it("distinguish an unfinished frame from a clean early disconnect", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(200, "text/event-stream", [
              Ok(<<
                "data: {\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"data\":\"réussi\"}}\n":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Invalid(
          "Invalid MCP event stream",
          cause(InvalidEvent(StreamBroken("Unfinished server event"))),
        )),
        Error(Invalid(
          "Invalid MCP event stream",
          cause(InvalidEvent(StreamBroken("Unfinished server event"))),
        )),
      ))
      |> or_fail_with(
        "Expected the HTTP adapter to distinguish an unfinished frame from a clean early disconnect",
      )
    }),
    it("fail on invalid event encoding", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(HttpResponse(200, "text/event-stream", [Ok(<<255, 10>>)])),
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Invalid(
          "Invalid MCP event stream",
          cause(
            InvalidEvent(ResponseUnreadable("Invalid UTF-8 in server event")),
          ),
        )),
        Error(Invalid(
          "Invalid MCP event stream",
          cause(
            InvalidEvent(ResponseUnreadable("Invalid UTF-8 in server event")),
          ),
        )),
      ))
      |> or_fail_with(
        "Expected the HTTP adapter to fail on invalid event encoding",
      )
    }),
    it("report an interrupted exchange after a heartbeat and no result", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(200, "text/event-stream", [Ok(<<": ping\n\n":utf8>>)]),
          ),
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Unavailable(
          "MCP exchange interrupted",
          cause(PostInterrupted(IntegerId(7))),
        )),
        Error(Unavailable(
          "MCP exchange interrupted",
          cause(PostInterrupted(IntegerId(7))),
        )),
      ))
      |> or_fail_with(
        "Expected the HTTP adapter to report an interrupted exchange after a heartbeat and no result",
      )
    }),
    it("surface the original send failure to the pending caller", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http = build_fixture(Error(PostFailed(string("reset"))))
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Failed("MCP transport failed", cause(PostFailed(string("reset"))))),
        Error(Failed("MCP transport failed", cause(PostFailed(string("reset"))))),
      ))
      |> or_fail_with(
        "Expected the HTTP adapter to surface the original send failure to the pending caller",
      )
    }),
    it("retain the receive error following a fragmented JSON reply", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(200, "application/json", [
              Ok(<<"{":utf8>>),
              Error(PostFailed(string("reset"))),
            ]),
          ),
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Failed("MCP transport failed", cause(PostFailed(string("reset"))))),
        Error(Failed("MCP transport failed", cause(PostFailed(string("reset"))))),
      ))
      |> or_fail_with(
        "Expected the HTTP adapter to retain the receive error following a fragmented JSON reply",
      )
    }),
    it("report transport loss while awaiting more event data", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(200, "text/event-stream", [
              Ok(<<"data: ":utf8>>),
              Error(PostFailed(string("reset"))),
            ]),
          ),
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Failed("MCP transport failed", cause(PostFailed(string("reset"))))),
        Error(Failed("MCP transport failed", cause(PostFailed(string("reset"))))),
      ))
      |> or_fail_with(
        "Expected the HTTP adapter to report transport loss while awaiting more event data",
      )
    }),
    it("refuse a success object on an HTTP error response", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(403, "application/json", [
              Ok(<<
                "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"data\":\"réussi\"}}":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Invalid(
          "Invalid MCP HTTP response",
          cause(InvalidHttpResponse(403, "application/json")),
        )),
        Error(Invalid(
          "Invalid MCP HTTP response",
          cause(InvalidHttpResponse(403, "application/json")),
        )),
      ))
      |> or_fail_with(
        "Expected the HTTP adapter to refuse a success object on an HTTP error response",
      )
    }),
    it("reject HTML returned for an MCP request", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(200, "text/html", [
              Ok(<<
                "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"data\":\"réussi\"}}":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Invalid(
          "Invalid MCP HTTP response",
          cause(InvalidHttpResponse(200, "text/html")),
        )),
        Error(Invalid(
          "Invalid MCP HTTP response",
          cause(InvalidHttpResponse(200, "text/html")),
        )),
      ))
      |> or_fail_with(
        "Expected the HTTP adapter to reject HTML returned for an MCP request",
      )
    }),
    it("reject event streams on an HTTP failure", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(503, "text/event-stream", [
              Ok(<<
                "data: {\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"data\":\"réussi\"}}\n\n":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Invalid(
          "Invalid MCP HTTP response",
          cause(InvalidHttpResponse(503, "text/event-stream")),
        )),
        Error(Invalid(
          "Invalid MCP HTTP response",
          cause(InvalidHttpResponse(503, "text/event-stream")),
        )),
      ))
      |> or_fail_with(
        "Expected the HTTP adapter to reject event streams on an HTTP failure",
      )
    }),
    it("preserve HTTP status and an unaddressed protocol error", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(400, "application/json", [
              Ok(<<
                "{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32600,\"message\":\"unsupported\"}}":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Failed(
          "MCP HTTP request rejected",
          cause(RejectedPost(
            400,
            RemoteFailure(None, -32_600, "unsupported", None),
          )),
        )),
        Error(Failed(
          "MCP HTTP request rejected",
          cause(RejectedPost(
            400,
            RemoteFailure(None, -32_600, "unsupported", None),
          )),
        )),
      ))
      |> or_fail_with(
        "Expected the HTTP adapter to preserve HTTP status and an unaddressed protocol error",
      )
    }),
    it("keep a server error private even on a successful stream", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        build_fixture(
          Ok(
            HttpResponse(200, "text/event-stream", [
              Ok(<<
                "data: {\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32001,\"message\":\"detail\"}}\n\n":utf8,
              >>),
            ]),
          ),
        )
      // Act
      let actual = #(send_request(outgoing, http), load_answer(pending))
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Failed(
          "MCP server returned an error",
          cause(RemoteFailure(Some(IntegerId(7)), -32_001, "detail", None)),
        )),
        Error(Failed(
          "MCP server returned an error",
          cause(RemoteFailure(Some(IntegerId(7)), -32_001, "detail", None)),
        )),
      ))
      |> or_fail_with(
        "Expected the HTTP adapter to keep a server error private even on a successful stream",
      )
    }),
    it("refuse a second dispatch of an already settled POST", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let assert Ok(Nil) =
        send_request(
          outgoing,
          build_fixture(
            Ok(
              HttpResponse(200, "application/json", [
                Ok(<<
                  "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"data\":\"réussi\"}}":utf8,
                >>),
              ]),
            ),
          ),
        )
      let assert Ok(_) = load_answer(pending)
      // Act
      let actual =
        send_request(
          outgoing,
          build_fixture(Error(PostFailed(string("reset")))),
        )
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(NotFound(
          "MCP request unavailable",
          cause(UnmatchedResponse(IntegerId(7))),
        )),
      )
      |> or_fail_with(
        "Expected the HTTP adapter to refuse a second dispatch of an already settled POST",
      )
    }),
    it("refuse a send after the transport closes", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      close_transport(transport)
      let assert Error(Unavailable(_, _)) = load_answer(pending)
      // Act
      let actual =
        send_request(
          outgoing,
          build_fixture(
            Ok(
              HttpResponse(200, "application/json", [
                Ok(<<
                  "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"data\":\"réussi\"}}":utf8,
                >>),
              ]),
            ),
          ),
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Unavailable("MCP connection closed", cause(ConnectionLost))),
      )
      |> or_fail_with(
        "Expected the HTTP adapter to refuse a send after the transport closes",
      )
    }),
    it("preserve a crashed send as a private diagnostic", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let http =
        HttpTransport(fn(_) { panic as "private" }, load_chunk, fn(_) { Nil })
      // Act
      let assert Error(Failed(
        _,
        AgentError(_, _, McpFailed(_, PostFailed(reason))),
      )) = send_request(outgoing, http)
      let actual = load_answer(pending)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed("MCP transport failed", cause(PostFailed(reason)))),
      )
      |> or_fail_with(
        "Expected the HTTP adapter to preserve a crashed send as a private diagnostic",
      )
    }),
    it("reject a competing generic reply once an exchange claims its ID", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let ready = new_subject()
      let _worker = spawn(fn() { run_blocked_post(outgoing, ready) })
      let resume = receive_forever(ready)
      // Act
      let actual =
        accept_document(
          transport,
          "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}",
        )
      send(resume, Nil)
      let assert Ok(_) = load_answer(pending)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(NotFound(
          "MCP request unavailable",
          cause(UnmatchedResponse(IntegerId(7))),
        )),
      )
      |> or_fail_with(
        "Expected the HTTP adapter to reject a competing generic reply once an exchange claims its ID",
      )
    }),
    it("refuse a concurrent send while the original exchange is pending", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(7))
      let outgoing = receive_forever(wire)
      let ready = new_subject()
      let _worker = spawn(fn() { run_blocked_post(outgoing, ready) })
      let resume = receive_forever(ready)
      // Act
      let actual =
        send_request(
          outgoing,
          build_fixture(Error(PostFailed(string("reset")))),
        )
      send(resume, Nil)
      let assert Ok(_) = load_answer(pending)
      close_transport(transport)
      // Assert
      actual
      |> should
      |> be_equal(
        Error(NotFound(
          "MCP request unavailable",
          cause(UnmatchedResponse(IntegerId(7))),
        )),
      )
      |> or_fail_with(
        "Expected the HTTP adapter to refuse a concurrent send while the original exchange is pending",
      )
    }),
    it(
      "settle a lost worker without closing other requests on the session",
      fn() {
        // Arrange
        let #(session, transport, wire) = open_transport("catalog")
        let pending = start_ping(session, IntegerId(7))
        let outgoing = receive_forever(wire)
        let ready = new_subject()
        let worker = spawn_unlinked(fn() { run_blocked_post(outgoing, ready) })
        let _resume = receive_forever(ready)
        let other = start_ping(session, TextId("7"))
        let second = receive_forever(wire)
        // Act
        kill(worker)
        let failed = load_answer(pending)
        let assert Ok(Nil) =
          send_request(
            second,
            build_fixture(
              Ok(
                HttpResponse(200, "application/json", [
                  Ok(<<
                    "{\"jsonrpc\":\"2.0\",\"id\":\"7\",\"result\":{\"data\":\"other\"}}":utf8,
                  >>),
                ]),
              ),
            ),
          )
        let actual = #(failed, load_answer(other))
        close_transport(transport)
        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(Unavailable(
            "MCP exchange interrupted",
            cause(PostInterrupted(IntegerId(7))),
          )),
          Ok(from_list([#("data", string("other"))])),
        ))
        |> or_fail_with(
          "Expected the HTTP adapter to settle a lost worker without closing other requests on the session",
        )
      },
    ),
  ])
}

fn receive_catalog(request: CatalogRequest) {
  let answer = selector_receive_forever(request.replies)
  demonitor_process(request.watch)
  answer
}

fn read_bad_catalog(message: String) {
  let #(session, transport, wire) = open_modern()
  let assert Ok(revision) = read_revision(session)
  let request = request_catalog(revision, IntegerId(8), catalog_query())
  let _sent = receive_forever(wire)
  let assert Ok(Matched(IntegerId(8))) = accept_document(transport, message)
  let answer = receive_catalog(request)
  close_transport(transport)
  answer
}

fn load_answer(pending: Pending) -> Answer {
  let answer = selector_receive_forever(pending.replies)
  demonitor_process(pending.watch)
  answer
}

fn run_caller(session: Session, id: RpcId, reply: Subject(Answer)) -> Nil {
  send(reply, load_answer(start_ping(session, id)))
}

fn run_transport(ready: Subject(Session)) -> Nil {
  let #(session, _owner, wire) = open_transport("catalog")
  send(ready, session)
  let _written = receive_forever(wire)
  Nil
}

fn cause(failure: McpFailure) -> AgentError {
  AgentError(None, None, McpFailed("catalog", failure))
}

fn build_fixture(
  response: Result(HttpResponse(List(Result(BitArray, McpFailure))), McpFailure),
) -> HttpTransport(List(Result(BitArray, McpFailure))) {
  HttpTransport(fn(_) { response }, load_chunk, fn(_) { Nil })
}

fn load_chunk(
  chunks: List(Result(BitArray, McpFailure)),
) -> Result(Option(#(BitArray, List(Result(BitArray, McpFailure)))), McpFailure) {
  case chunks {
    [] -> Ok(None)
    [Ok(bytes), ..rest] -> Ok(Some(#(bytes, rest)))
    [Error(reason), ..] -> Error(reason)
  }
}

fn run_blocked_post(outgoing: Outbound, ready: Subject(Subject(Nil))) -> Nil {
  let resume = new_subject()
  let http =
    HttpTransport(
      fn(_) {
        send(ready, resume)
        let Nil = receive_forever(resume)
        Ok(
          HttpResponse(200, "application/json", [
            Ok(<<
              "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"data\":\"réussi\"}}":utf8,
            >>),
          ]),
        )
      },
      load_chunk,
      fn(_) { Nil },
    )
  let assert Ok(Nil) = send_request(outgoing, http)
  Nil
}

fn open_legacy() -> #(Session, Transport, Subject(Outbound)) {
  let #(session, transport, wire) = open_transport("catalog")
  let probe = Discovery(IntegerId(7), "2026-07-28", "Harness", "1.0", new())
  let pending = probe_server(session, probe)
  let _outgoing = receive_forever(wire)
  let assert Ok(Matched(IntegerId(7))) =
    accept_document(
      transport,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32601,\"message\":\"unknown\"}}",
    )
  let assert Error(_) = load_answer(pending)
  #(session, transport, wire)
}

fn build_client() -> Discovery {
  Discovery(
    IntegerId(8),
    "2025-11-25",
    "Harness",
    "1.0",
    from_list([#("elicitation", object([]))]),
  )
}

fn open_initialized() -> #(Session, Transport, Subject(Outbound)) {
  let #(session, transport, wire) = open_legacy()
  let pending = initialize_peer(session, build_client())
  let _outgoing = receive_forever(wire)
  let assert Ok(Matched(IntegerId(8))) =
    accept_document(
      transport,
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"protocolVersion\":\"2025-11-25\",\"serverInfo\":{\"name\":\"catalog\",\"version\":\"1\"},\"capabilities\":{}}}",
    )
  let assert Ok(_) = load_answer(pending)
  #(session, transport, wire)
}

fn load_question(transport: Transport) -> Result(Incoming, Error(AgentError)) {
  accept_document(
    transport,
    "{\"jsonrpc\":\"2.0\",\"id\":\"check\",\"method\":\"elicitation/create\",\"params\":{\"message\":\"Confirm\",\"requestedSchema\":{\"type\":\"object\",\"properties\":{\"city\":{\"type\":\"string\"}}}}}",
  )
}

fn open_callbacks() -> #(Transport, Subject(Outbound)) {
  let #(session, transport, wire) = open_legacy()
  let client =
    Discovery(
      ..build_client(),
      capabilities: from_list([
        #("roots", object([])),
        #("sampling", object([])),
      ]),
    )
  let pending = initialize_peer(session, client)
  let _sent = receive_forever(wire)
  let assert Ok(Matched(IntegerId(8))) =
    accept_document(
      transport,
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"protocolVersion\":\"2025-11-25\",\"serverInfo\":{\"name\":\"catalog\",\"version\":\"1\"},\"capabilities\":{}}}",
    )
  let assert Ok(_) = load_answer(pending)
  let _notice = receive_forever(wire)
  #(transport, wire)
}

fn load_roots(transport: Transport) -> Result(Incoming, Error(AgentError)) {
  accept_document(
    transport,
    "{\"jsonrpc\":\"2.0\",\"id\":20,\"method\":\"roots/list\"}",
  )
}

fn load_sampling(transport: Transport) -> Result(Incoming, Error(AgentError)) {
  accept_document(
    transport,
    "{\"jsonrpc\":\"2.0\",\"id\":21,\"method\":\"sampling/createMessage\",\"params\":{\"messages\":[{\"role\":\"user\",\"content\":{\"type\":\"text\",\"text\":\"Hello\"}}],\"maxTokens\":50}}",
  )
}

fn select_workspace(
  paths: List(String),
) -> Sandbox(List(String), List(String), Bool, List(String)) {
  Sandbox(
    paths,
    fn(settings, _) { Ok(settings) },
    fn(_, _, allowed) {
      case allowed {
        True -> Ok(Nil)
        False -> Error(OperationDenied("private"))
      }
    },
    fn(resource, _, _) { Ok(resource) },
    fn(_) { Ok(Nil) },
  )
}

fn share_selected(
  request: RootRequest,
  paths: List(String),
  allowed: Bool,
) -> Result(Nil, Error(AgentError)) {
  let assert Ok(workspace) =
    start_session(select_workspace(paths), scope: Scope("red", RunId(nil)))
  let actor = Actor(ForPerson(Principal("lee", "red", [])), [])
  let result =
    share_paths(request, workspace, Request(RunId(nil), actor, allowed))
  let assert Ok(Nil) = stop_session(workspace)
  result
}

fn open_modern() -> #(Session, Transport, Subject(Outbound)) {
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
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"resultType\":\"complete\",\"supportedVersions\":[\"2026-07-28\"],\"capabilities\":{\"tools\":{}},\"ttlMs\":3000,\"cacheScope\":\"private\"}}",
    )
  let assert Ok(_) = load_answer(pending)
  #(session, transport, wire)
}

fn build_checked_tool() -> ToolCall(String) {
  let schema = {
    use query <- field("query", string_schema(), "Search term")
    build_schema(query)
  }
  ToolCall(
    IntegerId(8),
    "lookup",
    from_list([#("query", json_string("York"))]),
    schema,
    authorize_lookup,
  )
}

fn authorize_lookup(
  name: String,
  query: String,
) -> Result(Nil, Error(AgentError)) {
  case name, query {
    "lookup", "York" -> Ok(Nil)
    _, _ -> Error(Invalid("Permission denied", cause(InvalidEnvelope)))
  }
}

fn grant() -> CredentialBinding {
  CredentialBinding(
    CredentialId(nil),
    "red",
    "lee",
    Resource("https://tools.test/item"),
    Issuer("https://auth.test"),
    ClientId("client"),
    scope_set(["read", "write"]),
  )
}

fn get_credential(source: Source) {
  case source {
    Stored(binding) -> Ok(Credential(binding, "private handle"))
    CrashRead -> panic as "private read details"
    CrashSend -> Ok(Credential(grant(), "private handle"))
    Revoked -> Error(ConnectionLost)
  }
}

fn get_response(source: Source) {
  case source {
    CrashSend -> panic as "private send details"
    _ ->
      Ok(
        HttpResponse(200, "application/json", [
          Ok(<<"{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}":utf8>>),
        ]),
      )
  }
}

fn credential_transport(
  connection: Transport,
  source: Source,
  events: Subject(CredentialEvent),
) {
  CredentialTransport(
    connection,
    grant(),
    fn(request) {
      send(events, Loaded(request))
      get_credential(source)
    },
    fn(resource, handle, post) {
      send(events, Posted(resource, handle, post))
      get_response(source)
    },
    load_chunk,
    fn(_) { Nil },
  )
}

fn get_events(events: Subject(CredentialEvent)) -> List(CredentialEvent) {
  case receive_forever(events) {
    Finished -> []
    event -> [event, ..get_events(events)]
  }
}

fn observe_send(source: Source) {
  let #(session, connection, wire) = open_transport("catalog")
  let pending = start_ping(session, IntegerId(7))
  let outbound = receive_forever(wire)
  let events = new_subject()
  let transport = credential_transport(connection, source, events)
  let result = post_with_grant(outbound, transport)
  let answer = load_answer(pending)
  close_transport(connection)
  send(events, Finished)
  #(result, answer, get_events(events))
}

fn posted() -> CredentialEvent {
  Posted(
    grant().resource,
    "private handle",
    Post(
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"ping\"}",
      "application/json",
      "application/json, text/event-stream",
    ),
  )
}

fn catalog_query() {
  CatalogQuery(new_reference(), new())
}

fn load_page(query, lifetime) {
  let #(session, transport, wire) = open_modern()
  let assert Ok(revision) = read_revision(session)
  let pending = request_catalog(revision, IntegerId(8), query)
  let _sent = receive_forever(wire)
  let document =
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"result\":{\"resultType\":\"complete\",\"cacheScope\":\"private\",\"ttlMs\":"
    <> lifetime
    <> ",\"nextCursor\":\"a+/==?\",\"tools\":[]}}"
  let assert Ok(_) = accept_document(transport, document)
  let assert Ok(page) = receive_catalog(pending)
  #(session, transport, wire, page)
}
