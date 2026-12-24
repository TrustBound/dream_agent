//// Connection-local MCP correlation. The transport owns framing, socket
//// lifetime and credentials. The caller owns its wait policy. Only send
//// authorized requests. No ID here is an approval or an action reference.

import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  type McpFailure, ConnectionLost, ReusedRequest, UnmatchedResponse,
}
import dream_agent/identity.{type RpcId, IntegerId, TextId}
import dream_agent/internal/mcp/json_rpc.{
  type Packet, Notice, Request, Response, parse_packet,
}
import dream_agent/outcome.{McpFailed}
import dream_errors.{type Error}
import gleam/dict.{type Dict, get, has_key, insert, new}
import gleam/dynamic.{type Dynamic}
import gleam/erlang/process.{
  type Down, type Monitor, type Pid, type Selector, type Subject,
  demonitor_process, monitor, new_selector, new_subject, receive_forever, select,
  select_specific_monitor, selector_receive_forever, self, send, spawn,
}
import gleam/function.{identity}
import gleam/json.{type Json, dict, int, object, string, to_string}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error, try}

/// A private connection between a transport and its callers.
pub opaque type Session {
  /// Only the process can update the correlation table.
  Session(server: String, pid: Pid, inbox: Subject(Command))
}

/// Retain this handle in the adapter. Sharing a client session grants
/// neither the ability to inject replies nor permission to stop the router.
pub opaque type Transport {
  /// Bound to one connection at creation.
  Transport(session: Session)
}

/// One client request. Resolve the method-specific schema before dispatch.
pub type Call {
  /// The ID is local to this session. Omission and an empty object differ.
  Call(id: RpcId, method: String, params: Option(Dict(String, Json)))
}

/// An authorized transport writes the JSON document and handles framing.
pub type Outbound {
  /// Bind request-scoped streams to this same ID.
  Outbound(id: RpcId, document: String)
}

/// A result object awaits validation by the method-specific decoder.
pub type Answer =
  Result(Dict(String, Dynamic), Error(AgentError))

/// The requesting process owns both fields. Select once and release the
/// monitor on completion or abandonment. A local wait never cancels an effect.
pub type Pending {
  /// Losing the connection also resolves the selector.
  Pending(watch: Monitor, replies: Selector(Answer))
}

/// A packet delivered by the transport. Treat all peer content as untrusted.
pub type Incoming {
  /// The private result was sent directly to its original caller.
  Matched(id: RpcId)
  /// The server is asking for an operation. Check policy before answering.
  PeerRequest(id: RpcId, method: String, params: Option(Dict(String, Dynamic)))
  /// A one-way message. Never send a response.
  Notification(method: String, params: Option(Dict(String, Dynamic)))
}

type Command {
  Start(Call, Subject(Answer))
  Receive(Packet, Subject(Result(Incoming, Error(AgentError))))
  Stop
}

type State {
  State(
    server: String,
    outbound: Subject(Outbound),
    requests: Dict(RpcId, Option(Subject(Answer))),
  )
}

/// Start one session per connection in the owning transport process. Only this process can read the outgoing documents. Losing that process closes the session.
///
/// ### Connect a transport to a private session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_transport.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/mcp.{
///   type Incoming, type Outbound, type Session, type Transport, handle_packet,
///   start_session, stop_session,
/// }
/// import dream_errors.{type Error}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn open_transport(
///   server: String,
/// ) -> #(Session, Transport, Subject(Outbound)) {
///   start_session(server:)
/// }
///
/// pub fn accept_document(
///   transport: Transport,
///   document: String,
/// ) -> Result(Incoming, Error(AgentError)) {
///   handle_packet(transport, document)
/// }
///
/// pub fn close_transport(transport: Transport) -> Nil {
///   stop_session(transport)
/// }
/// ```
pub fn start_session(
  server server: String,
) -> #(Session, Transport, Subject(Outbound)) {
  let ready = new_subject()
  let owner = self()
  let outbound = new_subject()
  let pid = spawn(fn() { start_router(server, owner, ready, outbound) })
  let session = Session(server, pid, receive_forever(ready))
  #(session, Transport(session), outbound)
}

/// Submit once with a fresh wire ID. Select on the returned replies in this process and release the watch with `demonitor_process` on completion or abandonment. The harness decides when to stop waiting.
///
/// ### Start an independent client request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/identity.{type RpcId}
/// import dream_agent/mcp.{type Pending, type Session, Call, start_request}
/// import gleam/option.{None}
///
/// pub fn start_ping(session: Session, id: RpcId) -> Pending {
///   start_request(session, Call(id, "ping", None))
/// }
/// ```
pub fn start_request(session: Session, call: Call) -> Pending {
  let reply = new_subject()
  let watch = monitor(session.pid)
  let replies =
    new_selector()
    |> select(reply)
    |> select_specific_monitor(watch, handle_exit(_, session.server))
  send(session.inbox, Start(call, reply))
  Pending(watch, replies)
}

/// Route one complete document from this transport. An unknown ID or invalid message leaves all pending requests unchanged. A matched remote error goes to its caller.
///
/// ### Connect a transport to a private session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_transport.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/mcp.{
///   type Incoming, type Outbound, type Session, type Transport, handle_packet,
///   start_session, stop_session,
/// }
/// import dream_errors.{type Error}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn open_transport(
///   server: String,
/// ) -> #(Session, Transport, Subject(Outbound)) {
///   start_session(server:)
/// }
///
/// pub fn accept_document(
///   transport: Transport,
///   document: String,
/// ) -> Result(Incoming, Error(AgentError)) {
///   handle_packet(transport, document)
/// }
///
/// pub fn close_transport(transport: Transport) -> Nil {
///   stop_session(transport)
/// }
/// ```
pub fn handle_packet(
  transport: Transport,
  document: String,
) -> Result(Incoming, Error(AgentError)) {
  let session = transport.session
  use packet <- try(
    parse_packet(document) |> map_error(build_error(_, session.server)),
  )
  let reply = new_subject()
  let watch = monitor(session.pid)
  let selector =
    new_selector()
    |> select(reply)
    |> select_specific_monitor(watch, handle_exit(_, session.server))
  send(session.inbox, Receive(packet, reply))
  let result = selector_receive_forever(selector)
  demonitor_process(watch)
  result
}

/// Close this session when the transport disconnects. Callers receive a connection error for outstanding work. Reconcile effects before any new dispatch.
///
/// ### Connect a transport to a private session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_transport.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/mcp.{
///   type Incoming, type Outbound, type Session, type Transport, handle_packet,
///   start_session, stop_session,
/// }
/// import dream_errors.{type Error}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn open_transport(
///   server: String,
/// ) -> #(Session, Transport, Subject(Outbound)) {
///   start_session(server:)
/// }
///
/// pub fn accept_document(
///   transport: Transport,
///   document: String,
/// ) -> Result(Incoming, Error(AgentError)) {
///   handle_packet(transport, document)
/// }
///
/// pub fn close_transport(transport: Transport) -> Nil {
///   stop_session(transport)
/// }
/// ```
pub fn stop_session(transport: Transport) -> Nil {
  let session = transport.session
  let selector =
    new_selector() |> select_specific_monitor(monitor(session.pid), identity)
  send(session.inbox, Stop)
  let _stopped = selector_receive_forever(selector)
  Nil
}

fn start_router(
  server: String,
  owner: Pid,
  ready: Subject(Subject(Command)),
  outbound: Subject(Outbound),
) -> Nil {
  let inbox = new_subject()
  let selector =
    new_selector()
    |> select(inbox)
    |> select_specific_monitor(monitor(owner), handle_owner_exit)
  send(ready, inbox)
  run_router(selector, State(server, outbound, new()))
}

fn run_router(selector: Selector(Command), state: State) -> Nil {
  case selector_receive_forever(selector) {
    Stop -> Nil
    Start(call, reply) -> run_router(selector, handle_start(state, call, reply))
    Receive(packet, reply) ->
      run_router(selector, handle_input(state, packet, reply))
  }
}

fn handle_start(state: State, call: Call, reply: Subject(Answer)) -> State {
  case has_key(state.requests, call.id) {
    True -> {
      send(reply, Error(build_error(ReusedRequest(call.id), state.server)))
      state
    }
    False -> {
      let requests = insert(state.requests, call.id, Some(reply))
      send(state.outbound, Outbound(call.id, serialize_call(call)))
      State(..state, requests:)
    }
  }
}

fn handle_input(
  state: State,
  packet: Packet,
  reply: Subject(Result(Incoming, Error(AgentError))),
) -> State {
  let #(next, result) = route_input(state, packet)
  send(reply, result)
  next
}

fn route_input(
  state: State,
  packet: Packet,
) -> #(State, Result(Incoming, Error(AgentError))) {
  case packet {
    Request(id, method, params) -> #(state, Ok(PeerRequest(id, method, params)))
    Notice(method, params) -> #(state, Ok(Notification(method, params)))
    Response(id, answer) ->
      route_response(state, id, map_error(answer, build_error(_, state.server)))
  }
}

fn route_response(
  state: State,
  id: RpcId,
  answer: Answer,
) -> #(State, Result(Incoming, Error(AgentError))) {
  case get(state.requests, id) {
    Ok(Some(caller)) -> {
      send(caller, answer)
      #(
        State(..state, requests: insert(state.requests, id, None)),
        Ok(Matched(id)),
      )
    }
    Ok(None) | Error(Nil) -> #(
      state,
      Error(build_error(UnmatchedResponse(id), state.server)),
    )
  }
}

fn serialize_call(call: Call) -> String {
  let fields = case call.params {
    None -> []
    Some(params) -> [#("params", dict(params, identity, identity))]
  }
  object([
    #("jsonrpc", string("2.0")),
    #("id", id_to_json(call.id)),
    #("method", string(call.method)),
    ..fields
  ])
  |> to_string
}

fn id_to_json(id: RpcId) -> Json {
  case id {
    IntegerId(number) -> int(number)
    TextId(text) -> string(text)
  }
}

fn handle_owner_exit(_down: Down) -> Command {
  Stop
}

fn handle_exit(_down: Down, server: String) -> Result(a, Error(AgentError)) {
  Error(build_error(ConnectionLost, server))
}

fn build_error(reason: McpFailure, server: String) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, McpFailed(server, reason)))
}
