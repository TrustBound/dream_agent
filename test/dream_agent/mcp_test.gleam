//// Correlation through the public wire and monitor interfaces.

import dream_agent/error.{type AgentError, AgentError}
import dream_agent/failure.{
  type McpFailure, ConnectionLost, InvalidDocument, InvalidEnvelope,
  InvalidPacket, RemoteFailure, RepeatedMember, ReusedRequest, UnmatchedResponse,
}
import dream_agent/identity.{type RpcId, IntegerId, TextId}
import dream_agent/mcp.{
  type Answer, type Pending, type Session, Call, Matched, Notification, Outbound,
  PeerRequest, start_request,
}
import dream_agent/outcome.{McpFailed}
import dream_errors.{Conflict, Failed, Invalid, NotFound, Unavailable}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/dict.{from_list, new}
import gleam/dynamic.{int, string}
import gleam/dynamic/decode.{DecodeError}
import gleam/erlang/process.{
  type Subject, demonitor_process, new_subject, receive_forever,
  selector_receive_forever, send, spawn,
}
import gleam/json.{string as json_string}
import gleam/option.{None, Some}
import snippets/mcp_request.{start_ping}
import snippets/mcp_transport.{accept_document, close_transport, open_transport}

pub fn tests() -> TestSuite {
  describe("MCP connection", [
    it("encode an integer request without inventing parameters", fn() {
      // Arrange
      let #(session, transport, wire) = open_transport("catalog")
      let pending = start_ping(session, IntegerId(0))
      // Act
      let actual = receive_forever(wire)
      close_transport(transport)
      let _closed = load_answer(pending)
      // Assert
      actual
      |> should
      |> be_equal(Outbound(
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
        let actual = receive_forever(wire)
        close_transport(transport)
        let _closed = load_answer(pending)
        // Assert
        actual
        |> should
        |> be_equal(Outbound(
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
        let assert Outbound(IntegerId(7), _) = receive_forever(wire)
        let _other = spawn(fn() { run_caller(session, TextId("7"), two) })
        let assert Outbound(TextId("7"), _) = receive_forever(wire)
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
  ])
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
