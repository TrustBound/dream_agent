//// Connection-local MCP correlation. The transport owns framing, socket
//// lifetime and credentials. The caller owns its wait policy. Only send
//// authorized requests. No ID here is an approval or an action reference.

import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  type McpFailure, ConnectionLost, InvalidDocument, InvalidEnvelope,
  InvalidEvent, InvalidHttpResponse, PostFailed, PostInterrupted, RejectedPost,
  ReusedRequest, UnmatchedResponse, WrongResponse,
}
import dream_agent/identity.{type RpcId, IntegerId, TextId}
import dream_agent/internal/mcp/json_rpc.{
  type Packet, Notice, Request, Response, parse_packet,
}
import dream_agent/internal/provider/sse.{
  type Frame, type Reader, create_reader, parse_frame, validate_end,
}
import dream_agent/outcome.{McpFailed}
import dream_errors.{type Error}
import gleam/bit_array.{concat, to_string as bytes_to_string}
import gleam/dict.{type Dict, delete, get, has_key, insert, new}
import gleam/dynamic.{type Dynamic}
import gleam/erlang/process.{
  type Down, type Monitor, type Pid, type Selector, type Subject,
  demonitor_process, monitor, new_selector, new_subject, receive_forever, select,
  select_monitors, select_specific_monitor, selector_receive_forever, self, send,
  spawn,
}
import gleam/function.{identity}
import gleam/json.{type Json, dict, int, object, string, to_string}
import gleam/list.{reverse}
import gleam/option.{type Option, None, Some}
import gleam/result.{map, map_error, try}
import gleam/string.{lowercase, split_once, trim}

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
pub opaque type Outbound {
  /// Bind request-scoped streams to this same ID.
  Outbound(session: Session, id: RpcId, document: String)
}

/// An adapter supplies credentials, endpoint, version-specific headers and
/// resource lifetime. Run callbacks in the process that owns this HTTP exchange.
pub type HttpTransport(stream) {
  /// Each read gives bytes and the next cursor or None for end of body.
  HttpTransport(
    send_post: fn(Post) -> Result(HttpResponse(stream), McpFailure),
    next_chunk: fn(stream) -> Result(Option(#(BitArray, stream)), McpFailure),
    observe: fn(PostEvent) -> Nil,
  )
}

/// One serialized JSON-RPC request. Preserve the body exactly on the wire.
pub type Post {
  /// Include both media types when sending this request.
  Post(document: String, content_type: String, accept: String)
}

/// A response body belonging to this POST alone.
pub type HttpResponse(stream) {
  /// The adapter supplies the HTTP status and the actual Content-Type field.
  HttpResponse(status: Int, content_type: String, body: stream)
}

/// Private stream evidence. Validate server content before further use.
pub type PostEvent {
  /// An empty data event can supply an initial event ID on older servers.
  Primed(request: RpcId, event_id: String)
  /// An unsolicited message scoped to the originating POST.
  PostNotice(
    request: RpcId,
    event_id: String,
    method: String,
    params: Option(Dict(String, Dynamic)),
  )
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

type Exchange {
  Exchange(watch: Monitor, caller: Subject(Answer))
}

type Command {
  Start(Call, Subject(Answer))
  Claim(RpcId, Pid, Subject(Result(Exchange, Error(AgentError))))
  Finish(Exchange, Answer, Subject(Result(Nil, Error(AgentError))))
  Exited(Down)
  Receive(Packet, Subject(Result(Incoming, Error(AgentError))))
  Stop
}

type State {
  State(
    session: Session,
    owner: Monitor,
    posts: Dict(Monitor, #(RpcId, Subject(Answer))),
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

/// Read the correlation ID and encoded request for a custom wire adapter.
///
/// ### Send an outgoing request through its own HTTP exchange <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_post.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RpcId}
/// import dream_agent/mcp.{
///   type HttpTransport, type Outbound, outbound_to_wire, run_post,
/// }
/// import dream_errors.{type Error}
///
/// pub fn send_request(
///   outbound: Outbound,
///   transport: HttpTransport(stream),
/// ) -> Result(Nil, Error(AgentError)) {
///   run_post(outbound, transport)
/// }
///
/// pub fn read_document(outbound: Outbound) -> #(RpcId, String) {
///   outbound_to_wire(outbound)
/// }
/// ```
pub fn outbound_to_wire(outbound: Outbound) -> #(RpcId, String) {
  #(outbound.id, outbound.document)
}

/// Claim one outgoing document before sending it. A completed exchange settles
/// the original caller. Keep the adapter in a supervised process and close its
/// HTTP resources on every exit, including after a final event or failure.
///
/// ### Send an outgoing request through its own HTTP exchange <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_post.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RpcId}
/// import dream_agent/mcp.{
///   type HttpTransport, type Outbound, outbound_to_wire, run_post,
/// }
/// import dream_errors.{type Error}
///
/// pub fn send_request(
///   outbound: Outbound,
///   transport: HttpTransport(stream),
/// ) -> Result(Nil, Error(AgentError)) {
///   run_post(outbound, transport)
/// }
///
/// pub fn read_document(outbound: Outbound) -> #(RpcId, String) {
///   outbound_to_wire(outbound)
/// }
/// ```
pub fn run_post(
  outbound: Outbound,
  transport: HttpTransport(stream),
) -> Result(Nil, Error(AgentError)) {
  let session = outbound.session
  use claim <- try(run_command(session, Claim(outbound.id, self(), _)))
  let answer =
    run_exchange(outbound, transport)
    |> map_error(build_error(_, session.server))
  run_command(session, Finish(claim, answer, _))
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
  run_command(session, Receive(packet, _))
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

fn run_command(
  session: Session,
  command: fn(Subject(Result(a, Error(AgentError)))) -> Command,
) -> Result(a, Error(AgentError)) {
  let reply = new_subject()
  let watch = monitor(session.pid)
  let selector =
    new_selector()
    |> select(reply)
    |> select_specific_monitor(watch, handle_exit(_, session.server))
  send(session.inbox, command(reply))
  let result = selector_receive_forever(selector)
  demonitor_process(watch)
  result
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
    |> select_monitors(Exited)
  send(ready, inbox)
  run_router(
    selector,
    State(
      Session(server, self(), inbox),
      monitor(owner),
      new(),
      outbound,
      new(),
    ),
  )
}

fn run_router(selector: Selector(Command), state: State) -> Nil {
  case selector_receive_forever(selector) {
    Stop -> Nil
    Exited(down) -> handle_interruption(selector, state, down.monitor)
    Claim(id, worker, reply) ->
      run_router(selector, handle_claim(state, id, worker, reply))
    Finish(claim, answer, reply) ->
      run_router(selector, handle_finish(state, claim, answer, reply))
    Start(call, reply) -> run_router(selector, handle_start(state, call, reply))
    Receive(packet, reply) ->
      run_router(selector, handle_input(state, packet, reply))
  }
}

fn handle_start(state: State, call: Call, reply: Subject(Answer)) -> State {
  case has_key(state.requests, call.id) {
    True -> {
      send(
        reply,
        Error(build_error(ReusedRequest(call.id), state.session.server)),
      )
      state
    }
    False -> {
      let requests = insert(state.requests, call.id, Some(reply))
      send(
        state.outbound,
        Outbound(state.session, call.id, serialize_call(call)),
      )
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
      route_response(
        state,
        id,
        map_error(answer, build_error(_, state.session.server)),
      )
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
      Error(build_error(UnmatchedResponse(id), state.session.server)),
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

fn handle_claim(
  state: State,
  id: RpcId,
  worker: Pid,
  reply: Subject(Result(Exchange, Error(AgentError))),
) -> State {
  case get(state.requests, id) {
    Ok(Some(caller)) -> {
      let watch = monitor(worker)
      send(reply, Ok(Exchange(watch, caller)))
      State(
        ..state,
        requests: insert(state.requests, id, None),
        posts: insert(state.posts, watch, #(id, caller)),
      )
    }
    Ok(None) | Error(Nil) -> {
      send(
        reply,
        Error(build_error(UnmatchedResponse(id), state.session.server)),
      )
      state
    }
  }
}

fn handle_finish(
  state: State,
  claim: Exchange,
  answer: Answer,
  reply: Subject(Result(Nil, Error(AgentError))),
) -> State {
  demonitor_process(claim.watch)
  send(claim.caller, answer)
  send(reply, case answer {
    Ok(_) -> Ok(Nil)
    Error(reason) -> Error(reason)
  })
  State(..state, posts: delete(state.posts, claim.watch))
}

fn handle_interruption(
  selector: Selector(Command),
  state: State,
  watch: Monitor,
) -> Nil {
  let next = remove_exchange(state, watch)
  case watch == state.owner {
    True -> Nil
    False -> run_router(selector, next)
  }
}

fn remove_exchange(state: State, watch: Monitor) -> State {
  case get(state.posts, watch) {
    Ok(#(id, caller)) ->
      send(
        caller,
        Error(build_error(PostInterrupted(id), state.session.server)),
      )
    Error(Nil) -> Nil
  }
  State(..state, posts: delete(state.posts, watch))
}

@external(erlang, "dream_agent_hook_ffi", "run")
fn run_guarded(
  handler: fn(a, b) -> c,
  request: a,
  transport: b,
) -> Result(c, Dynamic)

fn run_exchange(
  outbound: Outbound,
  transport: HttpTransport(stream),
) -> Result(Dict(String, Dynamic), McpFailure) {
  use answer <- try(
    run_guarded(run_http, outbound, transport) |> map_error(PostFailed),
  )
  answer
}

fn run_http(
  outbound: Outbound,
  transport: HttpTransport(stream),
) -> Result(Dict(String, Dynamic), McpFailure) {
  let request =
    Post(
      outbound.document,
      "application/json",
      "application/json, text/event-stream",
    )
  use response <- try(transport.send_post(request))
  let success = response.status >= 200 && response.status < 300
  route_body(outbound.id, response, transport, success)
}

fn route_body(
  id: RpcId,
  response: HttpResponse(stream),
  transport: HttpTransport(stream),
  success: Bool,
) -> Result(Dict(String, Dynamic), McpFailure) {
  case get_media_type(response.content_type), success {
    "application/json", _ -> load_response(id, response, transport, success)
    "text/event-stream", True ->
      load_stream(id, response.body, transport, create_reader())
    _, _ -> Error(InvalidHttpResponse(response.status, response.content_type))
  }
}

fn get_media_type(content_type: String) -> String {
  case split_once(content_type, ";") {
    Ok(#(media, _)) -> lowercase(trim(media))
    Error(Nil) -> lowercase(trim(content_type))
  }
}

fn load_response(
  id: RpcId,
  response: HttpResponse(stream),
  transport: HttpTransport(stream),
  success: Bool,
) -> Result(Dict(String, Dynamic), McpFailure) {
  let result =
    load_document(response.body, transport, [])
    |> try(parse_packet)
    |> try(validate_response(_, id))
  validate_status(result, response, success)
}

fn validate_status(
  result: Result(Dict(String, Dynamic), McpFailure),
  response: HttpResponse(stream),
  success: Bool,
) -> Result(Dict(String, Dynamic), McpFailure) {
  case success, result {
    True, _ -> result
    False, Error(reason) -> Error(RejectedPost(response.status, reason))
    False, Ok(_) ->
      Error(InvalidHttpResponse(response.status, response.content_type))
  }
}

fn load_document(
  body: stream,
  transport: HttpTransport(stream),
  parts: List(BitArray),
) -> Result(String, McpFailure) {
  use chunk <- try(transport.next_chunk(body))
  case chunk {
    None -> parse_bytes(concat(reverse(parts)))
    Some(#(bytes, rest)) -> load_document(rest, transport, [bytes, ..parts])
  }
}

fn validate_response(
  packet: Packet,
  id: RpcId,
) -> Result(Dict(String, Dynamic), McpFailure) {
  case packet {
    Response(received, answer) if received == id -> answer
    Response(received, _) -> Error(WrongResponse(id, received))
    _ -> Error(InvalidEnvelope)
  }
}

fn load_stream(
  id: RpcId,
  body: stream,
  transport: HttpTransport(stream),
  reader: Reader,
) -> Result(Dict(String, Dynamic), McpFailure) {
  use chunk <- try(transport.next_chunk(body))
  case chunk {
    None -> validate_stream_end(reader, id)
    Some(#(bytes, rest)) -> handle_chunk(id, rest, transport, reader, bytes)
  }
}

fn validate_stream_end(
  reader: Reader,
  id: RpcId,
) -> Result(Dict(String, Dynamic), McpFailure) {
  use Nil <- try(validate_end(reader) |> map_error(InvalidEvent))
  Error(PostInterrupted(id))
}

fn handle_chunk(
  id: RpcId,
  body: stream,
  transport: HttpTransport(stream),
  reader: Reader,
  bytes: BitArray,
) -> Result(Dict(String, Dynamic), McpFailure) {
  use #(next, event) <- try(
    parse_frame(reader, bytes) |> map_error(InvalidEvent),
  )
  case event {
    None -> load_stream(id, body, transport, next)
    Some(#(frame, rest)) -> handle_frame(id, body, transport, next, frame, rest)
  }
}

fn handle_frame(
  id: RpcId,
  body: stream,
  transport: HttpTransport(stream),
  reader: Reader,
  frame: Frame,
  rest: BitArray,
) -> Result(Dict(String, Dynamic), McpFailure) {
  use answer <- try(handle_event(frame, id, transport.observe))
  case answer {
    None -> handle_chunk(id, body, transport, reader, rest)
    Some(reply) -> Ok(reply)
  }
}

fn handle_event(
  event: Frame,
  id: RpcId,
  observe: fn(PostEvent) -> Nil,
) -> Result(Option(Dict(String, Dynamic)), McpFailure) {
  case event.data {
    "" -> {
      observe(Primed(id, event.id))
      Ok(None)
    }
    document -> handle_document(parse_packet(document), event.id, id, observe)
  }
}

fn handle_document(
  packet: Result(Packet, McpFailure),
  event_id: String,
  id: RpcId,
  observe: fn(PostEvent) -> Nil,
) -> Result(Option(Dict(String, Dynamic)), McpFailure) {
  use decoded <- try(packet)
  case decoded {
    Notice(method, params) -> {
      observe(PostNotice(id, event_id, method, params))
      Ok(None)
    }
    final -> validate_response(final, id) |> map(Some)
  }
}

fn parse_bytes(bytes: BitArray) -> Result(String, McpFailure) {
  case bytes_to_string(bytes) {
    Ok(document) -> Ok(document)
    Error(Nil) -> Error(InvalidDocument)
  }
}

fn handle_exit(_down: Down, server: String) -> Result(a, Error(AgentError)) {
  Error(build_error(ConnectionLost, server))
}

fn build_error(reason: McpFailure, server: String) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, McpFailed(server, reason)))
}
