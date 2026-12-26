//// Connection-local MCP correlation. The transport owns framing, socket
//// lifetime and credentials. The caller owns its wait policy. Only send
//// authorized requests. No ID here is an approval or an action reference.

import dream_access.{type Actor}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  type McpFailure, type SandboxFailure, CatalogAudienceChanged, ConnectionLost,
  ContentUnavailable, CredentialChanged, CredentialConnectionChanged,
  CredentialLoadCrashed, CredentialSendCrashed, DiscoveryConflict,
  InvalidDocument, InvalidEnvelope, InvalidEvent, InvalidHttpResponse,
  InvalidPacket, PostFailed, PostInterrupted, RejectedPost, RemoteFailure,
  ReusedRequest, ToolListChanged, UnfinishedLine, UnmatchedResponse,
  WrongResponse,
}
import dream_agent/identity.{type RpcId, type RunId}
import dream_agent/internal/agent/authority.{get_organization}
import dream_agent/internal/agent/callback.{run_guarded}
import dream_agent/internal/mcp/json_rpc.{
  type Packet, Notice, Request, Response, parse_packet, serialize_request,
}
import dream_agent/internal/mcp/legacy.{
  build_handshake, build_parameters, serialize_answer, serialize_initialized,
}
import dream_agent/internal/provider/sse.{
  type Frame, type Reader, create_reader, parse_frame, validate_end,
}
import dream_agent/oauth.{type Credential, type CredentialBinding, type Resource}
import dream_agent/outcome.{McpFailed, SandboxFailed}
import dream_agent/provider.{
  type Admission, type AttemptResult, type ModelAttempt, type ModelEvent,
  type ModelReceipt, type Provider, ModelReceived, Recorded, run_attempt,
}
import dream_agent/sandbox.{
  type Sandbox, type Session as Workspace, Request as Operation, Scope,
  create_monitor, run_operation, start_session as open_sandbox,
  stop_session as close_sandbox,
}
import dream_agent/schema.{type Schema, parse_input}
import dream_errors.{type Error}
import gleam/bit_array.{concat, to_string as bytes_to_string}
import gleam/dict.{
  type Dict, delete, from_list, get, has_key, insert, map_values, new, to_list,
}
import gleam/dynamic.{type Dynamic, properties, string as dynamic_string}
import gleam/dynamic/decode.{
  type DecodeError, type Decoder, DecodeError, dict, dynamic, failure, field,
  float, int, list, map as decode_map, one_of, optional_field, run, string,
  success, then,
}
import gleam/erlang/process.{
  type Down, type ExitReason, type Monitor, type Pid, type Selector,
  type Subject, demonitor_process, map_selector, monitor, new_selector,
  new_subject, receive_forever, select, select_map, select_monitors,
  select_specific_monitor, selector_receive_forever, self, send, spawn,
  spawn_unlinked,
}
import gleam/erlang/reference.{type Reference, new as new_reference}
import gleam/float.{floor, truncate}
import gleam/function.{identity}
import gleam/json.{
  type Json, array as json_array, dict as json_dict, object, parse as parse_json,
  string as json_string, to_string as json_text,
}
import gleam/list.{contains, reverse, try_map}
import gleam/option.{type Option, None, Some}
import gleam/result.{map, map_error, replace_error, try, unwrap}
import gleam/string.{lowercase, split_once, trim}
import gleam/time/duration.{type Duration, to_seconds_and_nanoseconds}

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
  Outbound(
    session: Session,
    id: RpcId,
    document: String,
    expects_response: Bool,
  )
}

/// The harness associates an authorized grant with its exact connection.
/// Keep token material out of posts, events, returned errors and streams.
pub type CredentialTransport(handle, stream) {
  /// Check live authority and authenticate the stored binding on every load.
  /// The sender must use only the supplied resource, check redirects and
  /// attach credentials privately at the transport boundary.
  CredentialTransport(
    connection: Transport,
    grant: CredentialBinding,
    load: fn(CredentialBinding) -> Result(Credential(handle), McpFailure),
    send_post: fn(Resource, handle, Post) ->
      Result(HttpResponse(stream), McpFailure),
    next_chunk: fn(stream) -> Result(Option(#(BitArray, stream)), McpFailure),
    observe: fn(PostEvent) -> Nil,
  )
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

/// A tool description received from the peer. Verify the effective schema,
/// transport requirements and current authority before offering a tool.
pub type ToolOffer {
  /// Keep annotations and extensions as untrusted metadata.
  ToolOffer(
    name: String,
    input_schema: Dict(String, Dynamic),
    metadata: Dict(String, Dynamic),
  )
}

/// A harness-owned authorization context and the parameters of one request.
/// Rotate the reference whenever the credentials or authorized audience change.
/// Only the parameters are sent to the server.
pub type CatalogQuery {
  /// Use an opaque local reference. Never place credentials in the query.
  CatalogQuery(audience: Reference, parameters: Dict(String, Json))
}

/// Bind reuse to the request that produced the response. A fresh list still
/// requires current authority and a trusted schema before invoking a tool.
pub opaque type CatalogValidity {
  /// The response has no reusable lifetime.
  UseOnce
  /// Match the original parameters, audience and negotiated revision.
  Reusable(
    revision: ToolRevision,
    audience: Reference,
    parameters: Dict(String, String),
    milliseconds: Int,
  )
}

/// The server supplied an opaque cursor. Only an explicit request advances it.
pub opaque type CatalogContinuation {
  /// Preserve the negotiated connection, audience, parameters and cache scope.
  CatalogContinuation(
    revision: ToolRevision,
    query: CatalogQuery,
    scope: String,
  )
}

/// One response to tools/list. Keep this evidence private to its connection
/// and authorized audience. A list response need not contain every tool.
pub type ToolCatalog {
  /// Preserve the exact list revision and all response fields other than tools.
  ToolCatalog(
    revision: ToolRevision,
    tools: List(ToolOffer),
    metadata: Dict(String, Dynamic),
    validity: CatalogValidity,
    continuation: Option(CatalogContinuation),
  )
}

/// Select the correlated response once and release its monitor on completion
/// or abandonment, just as for a raw Pending request.
pub type CatalogRequest {
  /// A failed request or malformed response supplies no partial catalog.
  CatalogRequest(
    watch: Monitor,
    replies: Selector(Result(ToolCatalog, Error(AgentError))),
  )
}

/// A packet delivered by the transport. Treat all peer content as untrusted.
pub type Incoming {
  /// The private result was sent directly to its original caller.
  Matched(id: RpcId)
  /// The server is asking for an operation. Check policy before answering.
  PeerRequest(id: RpcId, method: String, params: Option(Dict(String, Dynamic)))
  /// Send the untrusted prompt through the application's authorized decision queue.
  ElicitationRequested(
    request: Elicitation,
    id: RpcId,
    params: Dict(String, Dynamic),
  )
  /// A negotiated request for the authorized sandbox's selected paths.
  RootsRequested(request: RootRequest)
  /// Check policy and budget before any model call.
  SamplingRequested(request: SamplingRequest)
  /// A one-way message. Never send a response.
  Notification(method: String, params: Option(Dict(String, Dynamic)))
}

/// Modes advertised by this client during initialization.
pub type ElicitationModes {
  /// Form values and browser acknowledgements use different reply shapes.
  ElicitationModes(form: Bool, url: Bool)
}

/// An authorized harness answers through this connection-specific handle.
pub opaque type RootRequest {
  /// The sandbox supplies the paths. Peer parameters cannot select them.
  RootRequest(session: Session, id: RpcId)
}

/// A model request initiated by a legacy peer. Treat its content as untrusted.
pub opaque type SamplingRequest {
  /// Only the connection that received the request can send its answer.
  SamplingRequest(session: Session, id: RpcId, params: Dict(String, Dynamic))
}

/// The harness chooses and authorizes the exact model attempt. The normal
/// provider gate and shared budget controls still apply after approval.
pub type Sampling(turn, budget) {
  /// Validate peer input and perform the run's permission checks in authorize.
  /// Review the model receipt before releasing any result to the peer.
  Sampling(
    authorize: fn(Dict(String, Dynamic)) ->
      Result(ModelAttempt, Error(AgentError)),
    provider: Provider,
    admission: Admission(turn, budget),
    events: Subject(ModelEvent),
    release: fn(ModelReceipt) -> Result(Dict(String, Json), Error(AgentError)),
  )
}

/// The original attempt evidence survives failure to queue the reply.
pub type SamplingResult(budget) {
  /// No response was released. Keep refusal and settlement evidence private.
  Withheld(attempt: AttemptResult(budget))
  /// Inspect delivery independently of the recorded provider receipt.
  Sampled(
    attempt: AttemptResult(budget),
    queued: Result(Nil, Error(AgentError)),
  )
}

type PeerOperation {
  ListRoots
  Sample
}

type PeerStatus {
  PendingOperation(PeerOperation)
  ClaimedOperation(PeerOperation)
  SentOperation
}

type PromptMode {
  Form
  Url
}

/// An incoming decision bound to exactly one server connection and request.
pub opaque type Elicitation {
  /// Only the connection router creates a reply handle.
  Elicitation(session: Session, id: RpcId)
}

/// A reviewed decision. Validate accepted content against the requested schema.
pub type LegacyAnswer {
  /// Return the authorized form values or omit content for URL mode.
  Accept(content: Option(Dict(String, Json)))
  /// The user refused the request.
  Decline
  /// The user dismissed the request.
  Cancel
}

/// A transport-local revision captured before resolving the authorized catalog.
pub opaque type ToolRevision {
  /// A list-change notification invalidates outstanding reads and prepared calls.
  ToolRevision(
    session: Session,
    stamp: Reference,
    modes: ElicitationModes,
    tasks: Bool,
  )
}

/// The harness resolves the current trusted declaration for the selected server.
/// Bind an authorized tool name to a checked schema, independently of peer hints.
pub type ToolCall(value) {
  /// Resolve and recheck current authority for the effective typed values.
  ToolCall(
    id: RpcId,
    name: String,
    arguments: Dict(String, Json),
    schema: Schema(value),
    authorize: fn(String, value) -> Result(Nil, Error(AgentError)),
  )
}

/// Describe the authorized client's preferred modern version and metadata.
pub type Discovery {
  /// Use a fresh wire ID. The HTTP adapter must mirror the method and version.
  Discovery(
    id: RpcId,
    version: String,
    client_name: String,
    client_version: String,
    capabilities: Dict(String, Json),
  )
}

/// Evidence from this connection's discovery exchange.
pub type Protocol {
  /// No discovery request has been submitted.
  Undiscovered
  /// Only this reply can supply the connection's protocol.
  Discovering(id: RpcId, requested: String)
  /// The server lists the requested version. Preserve its complete offer.
  Modern(version: String, supported: List(String))
  /// Inspect the server's versions and choose a mutual version explicitly.
  VersionRequired(supported: List(String))
  /// Correct the request. This server understands modern metadata.
  ModernRejected(code: Int)
  /// The peer sent a modern version error with invalid offer data.
  InvalidOffer(errors: List(DecodeError))
  /// The result did not satisfy the discovery schema.
  InvalidDiscovery(errors: List(DecodeError))
  /// Use the older initialization path before sending operations.
  LegacyHandshake
  /// Await the initialize response on this connection.
  Initializing(id: RpcId, requested: String, elicits: ElicitationModes)
  /// Initialization succeeded and the initialized notification was queued.
  Legacy(
    version: String,
    capabilities: Dict(String, Dynamic),
    elicits: ElicitationModes,
  )
  /// The server returned malformed initialization data.
  InvalidInitialization(errors: List(DecodeError))
  /// Inspect the private reply and resolve the transport failure or invalid result.
  Inconclusive
}

type RawAnswer =
  Result(Dict(String, Dynamic), McpFailure)

type Evidence {
  SharedWire
  HttpReply
  HttpRejection
  NoEvidence
}

type Observation {
  Observation(answer: RawAnswer, evidence: Evidence)
}

type Recipient {
  Recipient(caller: Subject(Answer), catalog: CatalogUse)
}

type CatalogUse {
  Unrelated
  Listing(Reference)
  Invocation(Reference)
}

type Exchange {
  Exchange(watch: Monitor, recipient: Recipient, id: RpcId, discover: Bool)
}

/// A command and argument vector bound to the selected sandbox.
pub opaque type StdioServer(settings, resource) {
  /// No implicit shell or host execution.
  StdioServer(
    name: String,
    command: String,
    arguments: List(String),
    inside: Sandbox(settings, resource, StdioOperation, Nil),
  )
}

/// The backend starts and owns the child for the lifetime of its resource.
/// Keep stderr separate and tie child exit to the end of stdout.
pub type StdioOperation {
  /// Forward raw output in order and report closure. Keep the child alive
  /// beyond the return of this operation.
  Launch(command: String, arguments: List(String), output: Subject(ChildOutput))
  /// Write the complete line to this resource's child and report the result.
  WriteLine(bytes: BitArray)
}

/// Messages from the selected sandbox. Send these from one ordered producer.
pub type ChildOutput {
  /// A chunk can contain partial or multiple documents.
  Stdout(bytes: BitArray)
  /// All stdout has been delivered.
  ChildClosed
  /// The backend could no longer supply the stream.
  ChildFailed(reason: SandboxFailure)
}

/// Private evidence for the transport owner. The ordinary request selector
/// still carries each caller's answer.
pub type StdioEvent {
  /// Inspect the incoming message under the negotiated protocol and policy.
  Received(message: Incoming)
  /// A failure of the transport or sandbox. Inspect the cause privately.
  StdioFailed(error: Error(AgentError))
  /// The resource process exited unexpectedly.
  SandboxLost(reason: ExitReason)
  /// The sandbox has finished releasing its child, or reported a failure.
  StdioStopped(cleanup: Result(Nil, Error(AgentError)))
}

/// The process that starts a server owns its lifetime. Share only Session
/// with request callers and retain this handle for explicit shutdown.
pub opaque type Stdio {
  /// Scoped to this instance of the child.
  Stdio(name: String, owner: Pid, stop: Subject(Closed))
}

type Closed =
  Subject(Result(Nil, Error(AgentError)))

type LaunchContext {
  LaunchContext(
    owner: Pid,
    run: RunId,
    actor: Actor,
    events: Subject(StdioEvent),
    ready: Subject(Result(#(Session, Stdio), Error(AgentError))),
  )
}

type Channel {
  Channel(
    backend: Workspace(StdioOperation, Nil),
    context: LaunchContext,
    failures: Subject(Error(AgentError)),
  )
}

type StdioSignal {
  OwnerLeft(Down)
  BackendLeft(Down)
  Shutdown(Closed)
  Output(ChildOutput)
  WriteFailed(Error(AgentError))
}

type WriterSignal {
  Document(Outbound)
  Disconnected(Down)
}

type Stream {
  Stream(transport: Transport, events: Subject(StdioEvent), run: RunId)
}

type End {
  Requested(Closed)
  Ended
}

type Startup {
  Started(Result(Nil, Error(AgentError)))
  Abandoned(Down)
}

type Command {
  Start(Call, Subject(Answer))
  Discover(Discovery, Subject(Answer))
  ReadToolRevision(Subject(Result(ToolRevision, Error(AgentError))))
  ModernCall(Reference, Call, Subject(Answer))
  ReadContent(Call, Subject(Answer))
  Initialize(Discovery, Subject(Answer))
  Respond(RpcId, LegacyAnswer, Subject(Result(Nil, Error(AgentError))))
  ReadProtocol(Subject(Result(Protocol, Error(AgentError))))
  Claim(RpcId, Pid, Subject(Result(Exchange, Error(AgentError))))
  Finish(Exchange, Observation, Subject(Result(Nil, Error(AgentError))))
  Exited(Down)
  Receive(Packet, Subject(Result(Incoming, Error(AgentError))))
  BeginPeer(RpcId, PeerOperation, Subject(Result(Nil, Error(AgentError))))
  FinishPeer(
    RpcId,
    PeerOperation,
    List(#(String, Json)),
    Subject(Result(Nil, Error(AgentError))),
  )
  Stop
}

type State {
  State(
    session: Session,
    owner: Monitor,
    posts: Dict(Monitor, #(RpcId, Subject(Answer))),
    outbound: Subject(Outbound),
    requests: Dict(RpcId, Option(Recipient)),
    protocol: Protocol,
    client: Option(Discovery),
    stamp: Reference,
    elicitations: Dict(RpcId, Option(PromptMode)),
    callbacks: Dict(RpcId, PeerStatus),
    offered: Dict(String, Json),
    capabilities: Dict(String, Dynamic),
  )
}

/// Define the command, argument vector and required isolation backend.
/// The backend authorizes both launch and writes for the supplied actor.
///
/// ### Run a stdio server in the selected sandbox <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_stdio.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Actor}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RunId}
/// import dream_agent/mcp.{
///   type Session, type Stdio, type StdioEvent, type StdioOperation, start_stdio,
///   stdio_server, stop_stdio,
/// }
/// import dream_agent/sandbox.{type Sandbox}
/// import dream_errors.{type Error}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn open_files(
///   backend: Sandbox(settings, resource, StdioOperation, Nil),
///   run: RunId,
///   actor: Actor,
///   events: Subject(StdioEvent),
/// ) -> Result(#(Session, Stdio), Error(AgentError)) {
///   stdio_server(
///     name: "files",
///     command: "mcp-files",
///     arguments: ["/workspace"],
///     inside: backend,
///   )
///   |> start_stdio(run: run, by: actor, events: events)
/// }
///
/// pub fn close_files(handle: Stdio) -> Result(Nil, Error(AgentError)) {
///   stop_stdio(handle)
/// }
/// ```
pub fn stdio_server(
  name name: String,
  command command: String,
  arguments arguments: List(String),
  inside inside: Sandbox(settings, resource, StdioOperation, Nil),
) -> StdioServer(settings, resource) {
  StdioServer(name, command, arguments, inside)
}

/// Start one sandboxed child and one connection. The calling process owns
/// this lifetime. Observe transport and cleanup failures via a private subject.
///
/// ### Run a stdio server in the selected sandbox <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_stdio.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Actor}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RunId}
/// import dream_agent/mcp.{
///   type Session, type Stdio, type StdioEvent, type StdioOperation, start_stdio,
///   stdio_server, stop_stdio,
/// }
/// import dream_agent/sandbox.{type Sandbox}
/// import dream_errors.{type Error}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn open_files(
///   backend: Sandbox(settings, resource, StdioOperation, Nil),
///   run: RunId,
///   actor: Actor,
///   events: Subject(StdioEvent),
/// ) -> Result(#(Session, Stdio), Error(AgentError)) {
///   stdio_server(
///     name: "files",
///     command: "mcp-files",
///     arguments: ["/workspace"],
///     inside: backend,
///   )
///   |> start_stdio(run: run, by: actor, events: events)
/// }
///
/// pub fn close_files(handle: Stdio) -> Result(Nil, Error(AgentError)) {
///   stop_stdio(handle)
/// }
/// ```
pub fn start_stdio(
  server: StdioServer(settings, resource),
  run run: RunId,
  by actor: Actor,
  events events: Subject(StdioEvent),
) -> Result(#(Session, Stdio), Error(AgentError)) {
  let ready = new_subject()
  let context = LaunchContext(self(), run, actor, events, ready)
  let pid = spawn_unlinked(fn() { start_child(server, context) })
  load_reply(pid, server.name, ready)
}

/// Stop dispatch and wait for sandbox teardown, including any blocked write.
/// Pending callers see connection loss. Check the private cleanup result.
///
/// ### Run a stdio server in the selected sandbox <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_stdio.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Actor}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RunId}
/// import dream_agent/mcp.{
///   type Session, type Stdio, type StdioEvent, type StdioOperation, start_stdio,
///   stdio_server, stop_stdio,
/// }
/// import dream_agent/sandbox.{type Sandbox}
/// import dream_errors.{type Error}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn open_files(
///   backend: Sandbox(settings, resource, StdioOperation, Nil),
///   run: RunId,
///   actor: Actor,
///   events: Subject(StdioEvent),
/// ) -> Result(#(Session, Stdio), Error(AgentError)) {
///   stdio_server(
///     name: "files",
///     command: "mcp-files",
///     arguments: ["/workspace"],
///     inside: backend,
///   )
///   |> start_stdio(run: run, by: actor, events: events)
/// }
///
/// pub fn close_files(handle: Stdio) -> Result(Nil, Error(AgentError)) {
///   stop_stdio(handle)
/// }
/// ```
pub fn stop_stdio(handle: Stdio) -> Result(Nil, Error(AgentError)) {
  let reply = new_subject()
  send(handle.stop, reply)
  load_reply(handle.owner, handle.name, reply)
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

/// Start a private server/discover exchange with a fresh ID before other work.
/// Select on the returned replies under the caller's wait policy and release
/// the watch. On HTTP use run_post. On stdio route documents via handle_packet.
/// Load the protocol after either a result or a remote error.
///
/// ### Probe a connection before using its tools <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_discovery.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/mcp.{
///   type Discovery, type Pending, type Protocol, type Session, load_protocol,
///   start_discovery,
/// }
/// import dream_errors.{type Error}
///
/// pub fn probe_server(session: Session, probe: Discovery) -> Pending {
///   start_discovery(session, probe)
/// }
///
/// pub fn read_protocol(session: Session) -> Result(Protocol, Error(AgentError)) {
///   load_protocol(session)
/// }
/// ```
pub fn start_discovery(session: Session, probe: Discovery) -> Pending {
  start_pending(session, Discover(probe, _))
}

/// Read this session's evidence. The raw answer remains with the original
/// caller. A legacy result requires a separate initialization exchange.
///
/// ### Probe a connection before using its tools <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_discovery.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/mcp.{
///   type Discovery, type Pending, type Protocol, type Session, load_protocol,
///   start_discovery,
/// }
/// import dream_errors.{type Error}
///
/// pub fn probe_server(session: Session, probe: Discovery) -> Pending {
///   start_discovery(session, probe)
/// }
///
/// pub fn read_protocol(session: Session) -> Result(Protocol, Error(AgentError)) {
///   load_protocol(session)
/// }
/// ```
pub fn load_protocol(session: Session) -> Result(Protocol, Error(AgentError)) {
  run_command(session, ReadProtocol)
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
  start_pending(session, Start(call, _))
}

@internal
pub fn start_content_read(session: Session, call: Call) -> Pending {
  start_pending(session, ReadContent(call, _))
}

@internal
pub fn get_server_name(session: Session) -> String {
  session.server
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

/// Use the existing request claim and HTTP response handling with
/// connection-bound credential loading. A different connection cannot
/// claim the request. A failed credential load settles the claimed request.
///
/// ### Send a request with a bound credential <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/credential_post.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/mcp.{
///   type CredentialTransport, type Outbound, run_authorized_post,
/// }
/// import dream_errors.{type Error}
///
/// pub fn post_with_grant(
///   outbound: Outbound,
///   transport: CredentialTransport(handle, stream),
/// ) -> Result(Nil, Error(AgentError)) {
///   run_authorized_post(outbound, transport)
/// }
/// ```
pub fn run_authorized_post(
  outbound: Outbound,
  transport: CredentialTransport(handle, stream),
) -> Result(Nil, Error(AgentError)) {
  case transport.connection.session == outbound.session {
    False ->
      Error(build_error(CredentialConnectionChanged, outbound.session.server))
    True ->
      run_post(
        outbound,
        HttpTransport(
          fn(post) { run_credential_post(post, transport) },
          transport.next_chunk,
          transport.observe,
        ),
      )
  }
}

/// Reject a queued modern tool request if the catalog changed before claim.
/// Once claimed, keep the call result even if the list changes during the POST.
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
  case outbound.expects_response {
    True -> run_request_post(outbound, transport)
    False -> Error(build_error(InvalidEnvelope, outbound.session.server))
  }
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

/// Check whether this outgoing document needs a correlated response.
///
/// ### Initialize an older peer and return a reviewed answer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_legacy.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/mcp.{
///   type Discovery, type Elicitation, type LegacyAnswer, type Outbound,
///   type Pending, type Session, is_request, save_legacy_answer,
///   start_initialization,
/// }
/// import dream_errors.{type Error}
///
/// pub fn initialize_peer(session: Session, client: Discovery) -> Pending {
///   start_initialization(session, client)
/// }
///
/// pub fn answer_peer(
///   request: Elicitation,
///   answer: LegacyAnswer,
/// ) -> Result(Nil, Error(AgentError)) {
///   save_legacy_answer(request, answer)
/// }
///
/// pub fn expects_reply(message: Outbound) -> Bool {
///   is_request(message)
/// }
/// ```
pub fn is_request(message: Outbound) -> Bool {
  message.expects_response
}

/// Begin initialization after discovery identifies a legacy peer.
///
/// ### Initialize an older peer and return a reviewed answer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_legacy.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/mcp.{
///   type Discovery, type Elicitation, type LegacyAnswer, type Outbound,
///   type Pending, type Session, is_request, save_legacy_answer,
///   start_initialization,
/// }
/// import dream_errors.{type Error}
///
/// pub fn initialize_peer(session: Session, client: Discovery) -> Pending {
///   start_initialization(session, client)
/// }
///
/// pub fn answer_peer(
///   request: Elicitation,
///   answer: LegacyAnswer,
/// ) -> Result(Nil, Error(AgentError)) {
///   save_legacy_answer(request, answer)
/// }
///
/// pub fn expects_reply(message: Outbound) -> Bool {
///   is_request(message)
/// }
/// ```
pub fn start_initialization(session: Session, client: Discovery) -> Pending {
  start_pending(session, Initialize(client, _))
}

/// Queue an authorized response once on the connection that received the request.
///
/// ### Initialize an older peer and return a reviewed answer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_legacy.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/mcp.{
///   type Discovery, type Elicitation, type LegacyAnswer, type Outbound,
///   type Pending, type Session, is_request, save_legacy_answer,
///   start_initialization,
/// }
/// import dream_errors.{type Error}
///
/// pub fn initialize_peer(session: Session, client: Discovery) -> Pending {
///   start_initialization(session, client)
/// }
///
/// pub fn answer_peer(
///   request: Elicitation,
///   answer: LegacyAnswer,
/// ) -> Result(Nil, Error(AgentError)) {
///   save_legacy_answer(request, answer)
/// }
///
/// pub fn expects_reply(message: Outbound) -> Bool {
///   is_request(message)
/// }
/// ```
pub fn save_legacy_answer(
  request: Elicitation,
  answer: LegacyAnswer,
) -> Result(Nil, Error(AgentError)) {
  run_command(request.session, Respond(request.id, answer, _))
}

/// Capture the connection revision before acquiring the effective tool list.
///
/// ### Use the negotiated client for tool requests <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/modern_tools.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RpcId}
/// import dream_agent/mcp.{
///   type Pending, type Session, type ToolCall, type ToolRevision,
///   load_tool_revision, start_tool_call, start_tool_list,
/// }
/// import dream_errors.{type Error}
/// import gleam/dict.{type Dict}
/// import gleam/json.{type Json}
///
/// pub fn discover_tools(
///   revision: ToolRevision,
///   id: RpcId,
///   parameters: Dict(String, Json),
/// ) -> Pending {
///   start_tool_list(revision, id, parameters)
/// }
///
/// pub fn invoke_tool(
///   revision: ToolRevision,
///   tool: ToolCall(value),
/// ) -> Result(Pending, Error(AgentError)) {
///   start_tool_call(revision, tool)
/// }
///
/// pub fn read_revision(
///   session: Session,
/// ) -> Result(ToolRevision, Error(AgentError)) {
///   load_tool_revision(session)
/// }
/// ```
pub fn load_tool_revision(
  session: Session,
) -> Result(ToolRevision, Error(AgentError)) {
  run_command(session, ReadToolRevision)
}

/// Request a modern tool list and decode its envelope and input schema shapes.
/// The response retains the original revision. The harness owns any caching,
/// applies its own authorization and decides whether to follow a cursor.
///
/// ### Read a tool catalog with its original revision <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/tool_catalog.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RpcId}
/// import dream_agent/mcp.{
///   type CatalogContinuation, type CatalogQuery, type CatalogRequest,
///   type ToolCatalog, type ToolRevision, is_catalog_fresh, start_next_catalog,
///   start_tool_catalog,
/// }
/// import dream_errors.{type Error}
/// import gleam/erlang/reference.{type Reference}
/// import gleam/time/duration.{type Duration}
///
/// pub fn request_catalog(
///   revision: ToolRevision,
///   id: RpcId,
///   query: CatalogQuery,
/// ) -> CatalogRequest {
///   start_tool_catalog(revision, id, query)
/// }
///
/// pub fn check_freshness(
///   catalog: ToolCatalog,
///   current: ToolRevision,
///   query: CatalogQuery,
///   age: Duration,
/// ) -> Bool {
///   is_catalog_fresh(catalog, current, query, elapsed: age)
/// }
///
/// pub fn next_page(
///   continuation: CatalogContinuation,
///   id: RpcId,
///   audience: Reference,
/// ) -> Result(CatalogRequest, Error(AgentError)) {
///   start_next_catalog(continuation, id, audience:)
/// }
/// ```
pub fn start_tool_catalog(
  revision: ToolRevision,
  id: RpcId,
  query: CatalogQuery,
) -> CatalogRequest {
  start_catalog_request(revision, id, query, None)
}

/// Use the next server cursor once per explicit request, with a fresh request
/// ID and the current audience reference. The router checks the original
/// revision again before dispatch. A page has its own receipt time and lifetime.
///
/// ### Read a tool catalog with its original revision <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/tool_catalog.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RpcId}
/// import dream_agent/mcp.{
///   type CatalogContinuation, type CatalogQuery, type CatalogRequest,
///   type ToolCatalog, type ToolRevision, is_catalog_fresh, start_next_catalog,
///   start_tool_catalog,
/// }
/// import dream_errors.{type Error}
/// import gleam/erlang/reference.{type Reference}
/// import gleam/time/duration.{type Duration}
///
/// pub fn request_catalog(
///   revision: ToolRevision,
///   id: RpcId,
///   query: CatalogQuery,
/// ) -> CatalogRequest {
///   start_tool_catalog(revision, id, query)
/// }
///
/// pub fn check_freshness(
///   catalog: ToolCatalog,
///   current: ToolRevision,
///   query: CatalogQuery,
///   age: Duration,
/// ) -> Bool {
///   is_catalog_fresh(catalog, current, query, elapsed: age)
/// }
///
/// pub fn next_page(
///   continuation: CatalogContinuation,
///   id: RpcId,
///   audience: Reference,
/// ) -> Result(CatalogRequest, Error(AgentError)) {
///   start_next_catalog(continuation, id, audience:)
/// }
/// ```
pub fn start_next_catalog(
  continuation: CatalogContinuation,
  id: RpcId,
  audience audience: Reference,
) -> Result(CatalogRequest, Error(AgentError)) {
  let CatalogContinuation(revision, query, scope) = continuation
  case audience == query.audience {
    True -> Ok(start_catalog_request(revision, id, query, Some(scope)))
    False -> Error(build_error(CatalogAudienceChanged, revision.session.server))
  }
}

/// Supply the current revision and the monotonic time elapsed since transport
/// receipt, including any time waiting to select the response. Fetch again if
/// receipt time is unknown. A true result grants no permission to call a tool.
///
/// ### Read a tool catalog with its original revision <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/tool_catalog.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RpcId}
/// import dream_agent/mcp.{
///   type CatalogContinuation, type CatalogQuery, type CatalogRequest,
///   type ToolCatalog, type ToolRevision, is_catalog_fresh, start_next_catalog,
///   start_tool_catalog,
/// }
/// import dream_errors.{type Error}
/// import gleam/erlang/reference.{type Reference}
/// import gleam/time/duration.{type Duration}
///
/// pub fn request_catalog(
///   revision: ToolRevision,
///   id: RpcId,
///   query: CatalogQuery,
/// ) -> CatalogRequest {
///   start_tool_catalog(revision, id, query)
/// }
///
/// pub fn check_freshness(
///   catalog: ToolCatalog,
///   current: ToolRevision,
///   query: CatalogQuery,
///   age: Duration,
/// ) -> Bool {
///   is_catalog_fresh(catalog, current, query, elapsed: age)
/// }
///
/// pub fn next_page(
///   continuation: CatalogContinuation,
///   id: RpcId,
///   audience: Reference,
/// ) -> Result(CatalogRequest, Error(AgentError)) {
///   start_next_catalog(continuation, id, audience:)
/// }
/// ```
pub fn is_catalog_fresh(
  catalog: ToolCatalog,
  current: ToolRevision,
  query: CatalogQuery,
  elapsed elapsed: Duration,
) -> Bool {
  case catalog.validity {
    UseOnce -> False
    Reusable(revision, audience, parameters, milliseconds) ->
      is_fresh_query(
        #(revision, audience, parameters),
        current,
        query,
        elapsed,
        milliseconds,
      )
  }
}

/// Send a tools list request using the metadata retained during discovery.
///
/// ### Use the negotiated client for tool requests <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/modern_tools.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RpcId}
/// import dream_agent/mcp.{
///   type Pending, type Session, type ToolCall, type ToolRevision,
///   load_tool_revision, start_tool_call, start_tool_list,
/// }
/// import dream_errors.{type Error}
/// import gleam/dict.{type Dict}
/// import gleam/json.{type Json}
///
/// pub fn discover_tools(
///   revision: ToolRevision,
///   id: RpcId,
///   parameters: Dict(String, Json),
/// ) -> Pending {
///   start_tool_list(revision, id, parameters)
/// }
///
/// pub fn invoke_tool(
///   revision: ToolRevision,
///   tool: ToolCall(value),
/// ) -> Result(Pending, Error(AgentError)) {
///   start_tool_call(revision, tool)
/// }
///
/// pub fn read_revision(
///   session: Session,
/// ) -> Result(ToolRevision, Error(AgentError)) {
///   load_tool_revision(session)
/// }
/// ```
pub fn start_tool_list(
  revision: ToolRevision,
  id: RpcId,
  parameters: Dict(String, Json),
) -> Pending {
  start_pending(revision.session, ModernCall(
    revision.stamp,
    Call(id, "tools/list", Some(parameters)),
    _,
  ))
}

/// Check the trusted tool schema and current authority before queuing a call.
///
/// ### Use the negotiated client for tool requests <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/modern_tools.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RpcId}
/// import dream_agent/mcp.{
///   type Pending, type Session, type ToolCall, type ToolRevision,
///   load_tool_revision, start_tool_call, start_tool_list,
/// }
/// import dream_errors.{type Error}
/// import gleam/dict.{type Dict}
/// import gleam/json.{type Json}
///
/// pub fn discover_tools(
///   revision: ToolRevision,
///   id: RpcId,
///   parameters: Dict(String, Json),
/// ) -> Pending {
///   start_tool_list(revision, id, parameters)
/// }
///
/// pub fn invoke_tool(
///   revision: ToolRevision,
///   tool: ToolCall(value),
/// ) -> Result(Pending, Error(AgentError)) {
///   start_tool_call(revision, tool)
/// }
///
/// pub fn read_revision(
///   session: Session,
/// ) -> Result(ToolRevision, Error(AgentError)) {
///   load_tool_revision(session)
/// }
/// ```
pub fn start_tool_call(
  revision: ToolRevision,
  tool: ToolCall(value),
) -> Result(Pending, Error(AgentError)) {
  start_tool_exchange(revision, tool, [], fn() { Ok(Nil) })
}

@internal
pub fn get_tool_session(revision: ToolRevision) -> Session {
  revision.session
}

@internal
pub fn get_input_modes(revision: ToolRevision) -> ElicitationModes {
  revision.modes
}

@internal
pub fn has_tasks(revision: ToolRevision) -> Bool {
  revision.tasks
}

@internal
pub fn start_task_exchange(revision: ToolRevision, call: Call) -> Pending {
  start_pending(revision.session, ModernCall(revision.stamp, call, _))
}

@internal
pub fn start_tool_exchange(
  revision: ToolRevision,
  tool: ToolCall(value),
  inputs: List(#(String, Json)),
  admit: fn() -> Result(Nil, Error(AgentError)),
) -> Result(Pending, Error(AgentError)) {
  let encoded_arguments = json_dict(tool.arguments, identity, identity)
  use input <- try(parse_input(json_text(encoded_arguments), using: tool.schema))
  use _ <- try(tool.authorize(tool.name, input))
  use Nil <- try(admit())
  let params =
    from_list([
      #("name", json_string(tool.name)),
      #("arguments", encoded_arguments),
      ..inputs
    ])
  let call = Call(tool.id, "tools/call", Some(params))
  Ok(start_pending(revision.session, ModernCall(revision.stamp, call, _)))
}

/// Claim the peer request and ask the selected sandbox for authorized file URIs.
///
/// ### Authorize a legacy callback <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/peer_callbacks.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/mcp.{
///   type RootRequest, type Sampling, type SamplingRequest, type SamplingResult,
///   run_roots, run_sampling,
/// }
/// import dream_agent/sandbox.{type Request, type Session}
/// import dream_errors.{type Error}
///
/// pub fn share_paths(
///   request: RootRequest,
///   sandbox: Session(operation, List(String)),
///   selection: Request(operation),
/// ) -> Result(Nil, Error(AgentError)) {
///   run_roots(request, sandbox, selection)
/// }
///
/// pub fn sample_model(
///   request: SamplingRequest,
///   policy: Sampling(turn, budget),
/// ) -> Result(SamplingResult(budget), Error(AgentError)) {
///   run_sampling(request, policy)
/// }
/// ```
pub fn run_roots(
  request: RootRequest,
  sandbox: Workspace(operation, List(String)),
  selection: sandbox.Request(operation),
) -> Result(Nil, Error(AgentError)) {
  use _ <- try(
    run_command(request.session, BeginPeer(request.id, ListRoots, _)),
  )
  use paths <- try(run_operation(sandbox, selection))
  use values <- try(try_map(paths, build_root(_, request.session.server)))
  let fields = [#("roots", json_array(values, identity))]
  run_command(request.session, FinishPeer(request.id, ListRoots, fields, _))
}

/// Claim once, authorize the exact attempt and run normal provider admission.
/// Review a recorded receipt before any release to the client connection.
///
/// ### Authorize a legacy callback <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/peer_callbacks.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/mcp.{
///   type RootRequest, type Sampling, type SamplingRequest, type SamplingResult,
///   run_roots, run_sampling,
/// }
/// import dream_agent/sandbox.{type Request, type Session}
/// import dream_errors.{type Error}
///
/// pub fn share_paths(
///   request: RootRequest,
///   sandbox: Session(operation, List(String)),
///   selection: Request(operation),
/// ) -> Result(Nil, Error(AgentError)) {
///   run_roots(request, sandbox, selection)
/// }
///
/// pub fn sample_model(
///   request: SamplingRequest,
///   policy: Sampling(turn, budget),
/// ) -> Result(SamplingResult(budget), Error(AgentError)) {
///   run_sampling(request, policy)
/// }
/// ```
pub fn run_sampling(
  request: SamplingRequest,
  sampling: Sampling(turn, budget),
) -> Result(SamplingResult(budget), Error(AgentError)) {
  use _ <- try(run_command(request.session, BeginPeer(request.id, Sample, _)))
  use attempt <- try(sampling.authorize(request.params))
  let result =
    run_attempt(
      attempt,
      sampling.provider,
      sampling.admission,
      events: sampling.events,
    )
  case result {
    Recorded(ModelReceived(_, receipt)) ->
      Ok(Sampled(result, save_sample(request, sampling.release(receipt))))
    _ -> Ok(Withheld(result))
  }
}

fn get_peer_capabilities(
  state: State,
  protocol: Protocol,
  answer: RawAnswer,
) -> Dict(String, Dynamic) {
  case state.protocol, protocol, answer {
    Discovering(..), Modern(..), Ok(fields) -> get_declared_capabilities(fields)
    Initializing(..), Legacy(_, caps, _), _ -> caps
    _, _, _ -> state.capabilities
  }
}

fn get_declared_capabilities(
  fields: Dict(String, Dynamic),
) -> Dict(String, Dynamic) {
  let document = properties(list.map(to_list(fields), build_property))
  run(document, field("capabilities", dict(string, dynamic), success))
  |> unwrap(new())
}

fn handle_content(state: State, call: Call, reply: Subject(Answer)) -> State {
  let document =
    properties(list.map(to_list(state.capabilities), build_property))
  case run(document, build_content_capability(call.method)) {
    Ok(_) -> apply_content_protocol(state, call, reply)
    Error(errors) -> {
      send(
        reply,
        Error(build_error(ContentUnavailable(errors), state.session.server)),
      )
      state
    }
  }
}

fn apply_content_protocol(
  state: State,
  call: Call,
  reply: Subject(Answer),
) -> State {
  // Only a completed handshake installs server capabilities.
  case state.protocol {
    Legacy(..) -> handle_start(state, call, reply)
    _ -> handle_modern(state, state.stamp, call, reply)
  }
}

fn build_content_capability(method: String) -> Decoder(Dict(String, Dynamic)) {
  case method {
    "prompts/get" -> field("prompts", dict(string, dynamic), success)
    "skills/get" -> build_skill_capability()
    _ -> field("resources", dict(string, dynamic), success)
  }
}

fn build_skill_capability() -> Decoder(Dict(String, Dynamic)) {
  use _resources <- field("resources", dict(string, dynamic))
  let skill =
    field("io.modelcontextprotocol/skills", dict(string, dynamic), success)
  field("extensions", skill, success)
}

fn handle_modern(
  state: State,
  stamp: Reference,
  call: Call,
  reply: Subject(Answer),
) -> State {
  case state.protocol, state.client, call.params, state.stamp == stamp {
    Modern(_, _), Some(client), Some(params), True -> {
      let effective = insert(params, "_meta", build_metadata(client))
      handle_start(state, Call(..call, params: Some(effective)), reply)
    }
    _, _, _, _ -> {
      // Only a negotiated revision can submit this command. A stale
      // selection must report the same conflict as a stale HTTP claim.
      send(reply, Error(build_error(ToolListChanged, state.session.server)))
      state
    }
  }
}

fn handle_revision(
  state: State,
  reply: Subject(Result(ToolRevision, Error(AgentError))),
) -> State {
  case state.protocol, state.client {
    Modern(_, _), Some(client) ->
      send(
        reply,
        Ok(ToolRevision(
          state.session,
          state.stamp,
          get_modes(client.capabilities),
          has_task_support(client, state),
        )),
      )
    _, _ ->
      send(reply, Error(build_error(DiscoveryConflict, state.session.server)))
  }
  state
}

fn save_sample(
  request: SamplingRequest,
  release: Result(Dict(String, Json), Error(AgentError)),
) -> Result(Nil, Error(AgentError)) {
  use fields <- try(release)
  run_command(request.session, FinishPeer(
    request.id,
    Sample,
    to_list(fields),
    _,
  ))
}

fn build_root(uri: String, server: String) -> Result(Json, Error(AgentError)) {
  case uri {
    "file://" <> path if path != "" -> Ok(object([#("uri", json_string(uri))]))
    _ -> Error(build_error(InvalidEnvelope, server))
  }
}

fn has_peer(state: State, id: RpcId) -> Bool {
  has_key(state.callbacks, id) || has_key(state.elicitations, id)
}

fn route_peer(
  state: State,
  id: RpcId,
  method: String,
  params: Option(Dict(String, Dynamic)),
) -> #(State, Result(Incoming, Error(AgentError))) {
  case state.protocol, has_peer(state, id) {
    Legacy(_, _, _), False -> handle_peer(state, id, method, params)
    _, _ -> #(state, Error(build_error(InvalidEnvelope, state.session.server)))
  }
}

fn handle_peer(
  state: State,
  id: RpcId,
  method: String,
  params: Option(Dict(String, Dynamic)),
) -> #(State, Result(Incoming, Error(AgentError))) {
  case method, params {
    "roots/list", _ ->
      save_peer(
        state,
        id,
        "roots",
        ListRoots,
        RootsRequested(RootRequest(state.session, id)),
      )
    "sampling/createMessage", Some(fields) ->
      save_peer(
        state,
        id,
        "sampling",
        Sample,
        SamplingRequested(SamplingRequest(state.session, id, fields)),
      )
    _, _ -> #(state, Error(build_error(InvalidEnvelope, state.session.server)))
  }
}

fn save_peer(
  state: State,
  id: RpcId,
  capability: String,
  operation: PeerOperation,
  event: Incoming,
) -> #(State, Result(Incoming, Error(AgentError))) {
  case has_key(state.offered, capability) {
    True -> #(
      State(
        ..state,
        callbacks: insert(state.callbacks, id, PendingOperation(operation)),
      ),
      Ok(event),
    )
    False -> #(state, Error(build_error(InvalidEnvelope, state.session.server)))
  }
}

fn start_peer(
  state: State,
  id: RpcId,
  operation: PeerOperation,
  reply: Subject(Result(Nil, Error(AgentError))),
) -> State {
  apply_peer_transition(
    state,
    id,
    PendingOperation(operation),
    ClaimedOperation(operation),
    None,
    reply,
  )
}

fn save_peer_reply(
  state: State,
  id: RpcId,
  operation: PeerOperation,
  fields: List(#(String, Json)),
  reply: Subject(Result(Nil, Error(AgentError))),
) -> State {
  apply_peer_transition(
    state,
    id,
    ClaimedOperation(operation),
    SentOperation,
    Some(fields),
    reply,
  )
}

fn apply_peer_transition(
  state: State,
  id: RpcId,
  expected: PeerStatus,
  next: PeerStatus,
  fields: Option(List(#(String, Json))),
  reply: Subject(Result(Nil, Error(AgentError))),
) -> State {
  case get(state.callbacks, id) == Ok(expected) {
    True -> {
      handle_peer_document(state, id, fields)
      send(reply, Ok(Nil))
      State(..state, callbacks: insert(state.callbacks, id, next))
    }
    False -> handle_stale_peer(state, id, reply)
  }
}

fn handle_peer_document(
  state: State,
  id: RpcId,
  fields: Option(List(#(String, Json))),
) -> Nil {
  case fields {
    None -> Nil
    Some(values) ->
      send(
        state.outbound,
        Outbound(state.session, id, serialize_answer(id, values), False),
      )
  }
}

fn handle_stale_peer(
  state: State,
  id: RpcId,
  reply: Subject(Result(Nil, Error(AgentError))),
) -> State {
  send(reply, Error(build_error(UnmatchedResponse(id), state.session.server)))
  state
}

fn handle_initialize(
  state: State,
  client: Discovery,
  reply: Subject(Answer),
) -> State {
  case state.protocol {
    LegacyHandshake -> start_legacy(state, client, reply)
    _ -> {
      send(reply, Error(build_error(DiscoveryConflict, state.session.server)))
      state
    }
  }
}

fn start_legacy(
  state: State,
  client: Discovery,
  reply: Subject(Answer),
) -> State {
  let params =
    build_parameters(
      client.version,
      client.client_name,
      client.client_version,
      client.capabilities,
    )
  let next =
    handle_start(state, Call(client.id, "initialize", Some(params)), reply)
  case has_key(state.requests, client.id) {
    True -> state
    False ->
      State(
        ..next,
        offered: client.capabilities,
        protocol: Initializing(
          client.id,
          client.version,
          get_modes(client.capabilities),
        ),
      )
  }
}

fn handle_handshake(
  state: State,
  id: RpcId,
  observation: Observation,
) -> Protocol {
  case state.protocol {
    Initializing(expected, requested, elicits) if id == expected ->
      parse_initialization(state, id, observation.answer, requested, elicits)
    _ -> apply_observation(state.protocol, id, observation)
  }
}

fn parse_initialization(
  state: State,
  id: RpcId,
  answer: RawAnswer,
  requested: String,
  elicits: ElicitationModes,
) -> Protocol {
  case answer {
    Error(_) -> Inconclusive
    Ok(payload) -> handle_initialized(state, id, payload, requested, elicits)
  }
}

fn handle_initialized(
  state: State,
  id: RpcId,
  payload: Dict(String, Dynamic),
  requested: String,
  elicits: ElicitationModes,
) -> Protocol {
  let value = properties(list.map(to_list(payload), build_property))
  case run(value, build_handshake()) {
    Error(errors) -> InvalidInitialization(errors)
    Ok(#(version, capabilities)) ->
      match_handshake(state, id, version, requested, capabilities, elicits)
  }
}

fn match_handshake(
  state: State,
  id: RpcId,
  version: String,
  requested: String,
  capabilities: Dict(String, Dynamic),
  elicits: ElicitationModes,
) -> Protocol {
  case version == requested {
    True -> {
      send(
        state.outbound,
        Outbound(state.session, id, serialize_initialized(), False),
      )
      Legacy(version, capabilities, elicits)
    }
    False -> VersionRequired([version])
  }
}

fn has_task_support(client: Discovery, state: State) -> Bool {
  let offered = json_dict(client.capabilities, identity, identity)
  let server = properties(list.map(to_list(state.capabilities), build_property))
  let tasks =
    field("io.modelcontextprotocol/tasks", dict(string, dynamic), success)
  let decoder = field("extensions", tasks, success)
  case parse_json(json_text(offered), decoder), run(server, decoder) {
    Ok(_), Ok(_) -> True
    _, _ -> False
  }
}

fn get_modes(capabilities: Dict(String, Json)) -> ElicitationModes {
  case get(capabilities, "elicitation") {
    Error(Nil) -> ElicitationModes(False, False)
    Ok(value) -> parse_modes(value)
  }
}

fn parse_modes(value: Json) -> ElicitationModes {
  parse_json(json_text(value), dict(string, dict(string, dynamic)))
  |> map(build_modes)
  |> unwrap(ElicitationModes(False, False))
}

fn build_modes(modes: Dict(String, Dict(String, Dynamic))) -> ElicitationModes {
  ElicitationModes(
    modes == new() || has_key(modes, "form"),
    has_key(modes, "url"),
  )
}

fn route_elicitation(
  state: State,
  id: RpcId,
  params: Option(Dict(String, Dynamic)),
) -> #(State, Result(Incoming, Error(AgentError))) {
  case state.protocol, params, has_peer(state, id) {
    Legacy(_, _, modes), Some(fields), False ->
      handle_elicitation(state, id, fields, modes)
    _, _, _ -> #(
      state,
      Error(build_error(InvalidEnvelope, state.session.server)),
    )
  }
}

fn handle_elicitation(
  state: State,
  id: RpcId,
  fields: Dict(String, Dynamic),
  modes: ElicitationModes,
) -> #(State, Result(Incoming, Error(AgentError))) {
  let value = properties(list.map(to_list(fields), build_property))
  case run(value, build_prompt()) {
    Error(errors) -> #(
      state,
      Error(build_error(InvalidPacket(errors), state.session.server)),
    )
    Ok(mode) -> route_mode(mode, modes, state, id, fields)
  }
}

fn route_mode(
  mode: String,
  modes: ElicitationModes,
  state: State,
  id: RpcId,
  fields: Dict(String, Dynamic),
) -> #(State, Result(Incoming, Error(AgentError))) {
  case mode {
    "form" if modes.form -> save_prompt(state, id, fields, Form)
    "url" if modes.url -> save_prompt(state, id, fields, Url)
    _ -> #(state, Error(build_error(InvalidEnvelope, state.session.server)))
  }
}

fn build_prompt() -> Decoder(String) {
  use _ <- field("message", string)
  use mode <- optional_field("mode", "form", string)
  build_fields(mode)
}

fn build_fields(mode: String) -> Decoder(String) {
  case mode {
    "form" -> build_form(mode)
    "url" -> build_url(mode)
    _ -> success(mode)
  }
}

fn build_form(mode: String) -> Decoder(String) {
  use _ <- field("requestedSchema", dict(string, dynamic))
  success(mode)
}

fn build_url(mode: String) -> Decoder(String) {
  use _ <- field("url", string)
  use _ <- field("elicitationId", string)
  success(mode)
}

fn save_prompt(
  state: State,
  id: RpcId,
  fields: Dict(String, Dynamic),
  mode: PromptMode,
) -> #(State, Result(Incoming, Error(AgentError))) {
  let next =
    State(..state, elicitations: insert(state.elicitations, id, Some(mode)))
  #(next, Ok(ElicitationRequested(Elicitation(state.session, id), id, fields)))
}

fn handle_decision(
  state: State,
  id: RpcId,
  answer: LegacyAnswer,
  reply: Subject(Result(Nil, Error(AgentError))),
) -> State {
  case get(state.elicitations, id) {
    Ok(Some(mode)) -> handle_mode(state, id, answer, reply, mode)
    Ok(None) | Error(Nil) -> {
      send(
        reply,
        Error(build_error(UnmatchedResponse(id), state.session.server)),
      )
      state
    }
  }
}

fn handle_mode(
  state: State,
  id: RpcId,
  answer: LegacyAnswer,
  reply: Subject(Result(Nil, Error(AgentError))),
  mode: PromptMode,
) -> State {
  case mode, answer {
    Url, Accept(Some(_)) | Form, Accept(None) -> {
      send(reply, Error(build_error(InvalidEnvelope, state.session.server)))
      state
    }
    _, _ -> {
      let document = serialize_answer(id, build_decision(answer))
      send(state.outbound, Outbound(state.session, id, document, False))
      send(reply, Ok(Nil))
      State(..state, elicitations: insert(state.elicitations, id, None))
    }
  }
}

fn build_decision(answer: LegacyAnswer) -> List(#(String, Json)) {
  case answer {
    Decline -> [#("action", json_string("decline"))]
    Cancel -> [#("action", json_string("cancel"))]
    Accept(None) -> [#("action", json_string("accept"))]
    Accept(Some(values)) -> [
      #("action", json_string("accept")),
      #("content", json_dict(values, identity, identity)),
    ]
  }
}

fn run_credential_post(
  post: Post,
  transport: CredentialTransport(handle, stream),
) -> Result(HttpResponse(stream), McpFailure) {
  // A failed adapter may include token-bearing arguments in an exception.
  use loaded <- try(replace_error(
    run_guarded(load_credential, transport.grant, transport.load),
    CredentialLoadCrashed,
  ))
  use credential <- try(loaded)
  case credential.binding == transport.grant {
    False -> Error(CredentialChanged)
    True -> run_credential_send(post, transport, credential.handle)
  }
}

fn load_credential(
  binding: CredentialBinding,
  load: fn(CredentialBinding) -> Result(Credential(handle), McpFailure),
) -> Result(Credential(handle), McpFailure) {
  load(binding)
}

fn run_credential_send(
  post: Post,
  transport: CredentialTransport(handle, stream),
  handle: handle,
) -> Result(HttpResponse(stream), McpFailure) {
  use result <- try(replace_error(
    run_guarded(run_sender, transport, #(handle, post)),
    CredentialSendCrashed,
  ))
  result
}

fn run_sender(
  transport: CredentialTransport(handle, stream),
  request: #(handle, Post),
) -> Result(HttpResponse(stream), McpFailure) {
  let #(handle, post) = request
  transport.send_post(transport.grant.resource, handle, post)
}

fn run_request_post(
  outbound: Outbound,
  transport: HttpTransport(stream),
) -> Result(Nil, Error(AgentError)) {
  let session = outbound.session
  use claim <- try(run_command(session, Claim(outbound.id, self(), _)))
  let observation = run_exchange(outbound, transport, claim.discover)
  run_command(session, Finish(claim, observation, _))
}

fn start_pending(
  session: Session,
  command: fn(Subject(Answer)) -> Command,
) -> Pending {
  let reply = new_subject()
  let watch = monitor(session.pid)
  let replies =
    new_selector()
    |> select(reply)
    |> select_specific_monitor(watch, handle_exit(_, session.server))
  send(session.inbox, command(reply))
  Pending(watch, replies)
}

fn run_command(
  session: Session,
  command: fn(Subject(Result(a, Error(AgentError)))) -> Command,
) -> Result(a, Error(AgentError)) {
  let reply = new_subject()
  send(session.inbox, command(reply))
  load_reply(session.pid, session.server, reply)
}

fn load_reply(
  pid: Pid,
  server: String,
  reply: Subject(Result(a, Error(AgentError))),
) -> Result(a, Error(AgentError)) {
  let watch = monitor(pid)
  let selector =
    new_selector()
    |> select(reply)
    |> select_specific_monitor(watch, handle_exit(_, server))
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
      Undiscovered,
      None,
      new_reference(),
      new(),
      new(),
      new(),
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
    BeginPeer(id, operation, reply) ->
      run_router(selector, start_peer(state, id, operation, reply))
    FinishPeer(id, operation, fields, reply) ->
      run_router(selector, save_peer_reply(state, id, operation, fields, reply))
    Initialize(client, reply) ->
      run_router(selector, handle_initialize(state, client, reply))
    Respond(id, answer, reply) ->
      run_router(selector, handle_decision(state, id, answer, reply))
    ReadToolRevision(reply) ->
      run_router(selector, handle_revision(state, reply))
    ReadContent(call, reply) ->
      run_router(selector, handle_content(state, call, reply))
    ModernCall(stamp, call, reply) ->
      run_router(selector, handle_modern(state, stamp, call, reply))
    Discover(probe, reply) ->
      run_router(selector, handle_discovery(state, probe, reply))
    ReadProtocol(reply) -> run_router(selector, handle_read(state, reply))
    Receive(packet, reply) ->
      run_router(selector, handle_input(state, packet, reply))
  }
}

fn handle_read(
  state: State,
  reply: Subject(Result(Protocol, Error(AgentError))),
) -> State {
  send(reply, Ok(state.protocol))
  state
}

fn handle_discovery(
  state: State,
  probe: Discovery,
  reply: Subject(Answer),
) -> State {
  case state.protocol {
    Undiscovered | Inconclusive | InvalidDiscovery(_) ->
      start_probe(state, probe, reply)
    _ -> {
      send(reply, Error(build_error(DiscoveryConflict, state.session.server)))
      state
    }
  }
}

fn start_probe(
  state: State,
  probe: Discovery,
  reply: Subject(Answer),
) -> State {
  let next = handle_start(state, build_probe(probe), reply)
  case has_key(state.requests, probe.id) {
    True -> state
    False ->
      State(
        ..next,
        client: Some(probe),
        protocol: Discovering(probe.id, probe.version),
      )
  }
}

fn build_probe(probe: Discovery) -> Call {
  let meta = build_metadata(probe)
  Call(probe.id, "server/discover", Some(from_list([#("_meta", meta)])))
}

fn build_metadata(probe: Discovery) -> Json {
  let client =
    object([
      #("name", json_string(probe.client_name)),
      #("version", json_string(probe.client_version)),
    ])
  let meta =
    object([
      #("io.modelcontextprotocol/protocolVersion", json_string(probe.version)),
      #("io.modelcontextprotocol/clientInfo", client),
      #(
        "io.modelcontextprotocol/clientCapabilities",
        json_dict(probe.capabilities, identity, identity),
      ),
    ])
  meta
}

fn is_probe(protocol: Protocol, id: RpcId) -> Bool {
  case protocol {
    Discovering(expected, _) -> id == expected
    _ -> False
  }
}

fn apply_observation(
  protocol: Protocol,
  id: RpcId,
  observation: Observation,
) -> Protocol {
  case protocol {
    Discovering(expected, version) if expected == id ->
      parse_evidence(observation, version)
    _ -> protocol
  }
}

fn parse_evidence(observation: Observation, version: String) -> Protocol {
  case observation {
    Observation(Ok(payload), _) -> parse_discovery(payload, version)
    Observation(Error(RemoteFailure(_, code, _, data)), SharedWire) ->
      parse_rejection(code, data, version)
    Observation(Error(RejectedPost(400, reason)), HttpRejection) ->
      parse_bad_request(reason, version)
    Observation(Error(RemoteFailure(_, code, _, data)), HttpReply) ->
      parse_modern_error(code, data, version)
    _ -> Inconclusive
  }
}

fn parse_bad_request(reason: McpFailure, version: String) -> Protocol {
  case reason {
    RemoteFailure(_, code, _, data) -> parse_rejection(code, data, version)
    InvalidDocument
    | InvalidPacket([DecodeError("Field", "Nothing", ["jsonrpc"])]) ->
      LegacyHandshake
    _ -> Inconclusive
  }
}

fn parse_rejection(
  code: Int,
  data: Option(Dynamic),
  version: String,
) -> Protocol {
  case parse_modern_error(code, data, version) {
    Inconclusive -> LegacyHandshake
    decision -> decision
  }
}

fn parse_modern_error(
  code: Int,
  data: Option(Dynamic),
  version: String,
) -> Protocol {
  case code, data {
    -32_022, Some(payload) -> parse_versions(payload, version)
    -32_022, _ | -32_021, _ | -32_020, _ -> ModernRejected(code)
    _, _ -> Inconclusive
  }
}

fn parse_versions(payload: Dynamic, version: String) -> Protocol {
  case run(payload, build_versions()) {
    Ok(#(requested, supported)) if requested == version ->
      VersionRequired(supported)
    Error(errors) -> InvalidOffer(errors)
    Ok(_) -> ModernRejected(-32_022)
  }
}

fn build_versions() -> Decoder(#(String, List(String))) {
  use requested <- field("requested", string)
  use supported <- field("supported", list(string))
  success(#(requested, supported))
}

fn start_catalog_request(
  revision: ToolRevision,
  id: RpcId,
  query: CatalogQuery,
  scope: Option(String),
) -> CatalogRequest {
  let pending = start_tool_list(revision, id, query.parameters)
  CatalogRequest(
    pending.watch,
    map_selector(pending.replies, parse_catalog(_, revision, query, scope)),
  )
}

fn is_fresh_query(
  original: #(ToolRevision, Reference, Dict(String, String)),
  current: ToolRevision,
  query: CatalogQuery,
  elapsed: Duration,
  milliseconds: Int,
) -> Bool {
  case original == #(current, query.audience, get_catalog_parameters(query)) {
    True -> is_fresh_age(elapsed, milliseconds)
    False -> False
  }
}

fn is_fresh_age(elapsed: Duration, milliseconds: Int) -> Bool {
  let #(seconds, nanos) = to_seconds_and_nanoseconds(elapsed)
  let age = seconds * 1_000_000_000 + nanos
  case age {
    value if value >= 0 -> value < milliseconds * 1_000_000
    _ -> False
  }
}

fn get_catalog_parameters(query: CatalogQuery) -> Dict(String, String) {
  // The router overwrites _meta with this revision's negotiated metadata.
  query.parameters |> delete("_meta") |> map_values(serialize_parameter)
}

fn serialize_parameter(_key: String, value: Json) -> String {
  json_text(value)
}

fn parse_catalog(
  answer: Answer,
  revision: ToolRevision,
  query: CatalogQuery,
  previous: Option(String),
) -> Result(ToolCatalog, Error(AgentError)) {
  use fields <- try(answer)
  let document = properties(list.map(to_list(fields), build_property))
  case run(document, build_catalog(previous)) {
    Ok(#(tools, lifetime, scope, cursor)) -> {
      let validity = create_validity(revision, query, lifetime)
      let next =
        option.map(cursor, create_continuation(_, revision, query, scope))
      Ok(ToolCatalog(revision, tools, delete(fields, "tools"), validity, next))
    }
    Error(errors) ->
      Error(build_error(InvalidPacket(errors), revision.session.server))
  }
}

fn create_continuation(
  cursor: String,
  revision: ToolRevision,
  query: CatalogQuery,
  scope: String,
) -> CatalogContinuation {
  let parameters = insert(query.parameters, "cursor", json_string(cursor))
  CatalogContinuation(revision, CatalogQuery(..query, parameters:), scope)
}

fn build_catalog(
  previous: Option(String),
) -> Decoder(#(List(ToolOffer), Option(Int), String, Option(String))) {
  use _kind <- field("resultType", then(string, require_complete))
  use lifetime <- field("ttlMs", build_lifetime())
  use scope <- field("cacheScope", then(string, require_scope(_, previous)))
  use cursor <- optional_field("nextCursor", None, decode_map(string, Some))
  use tools <- field("tools", list(build_offer()))
  success(#(tools, lifetime, scope, cursor))
}

fn build_lifetime() -> Decoder(Option(Int)) {
  one_of(decode_map(int, Some), or: [decode_map(float, get_whole_milliseconds)])
}

fn get_whole_milliseconds(value: Float) -> Option(Int) {
  case floor(value) == value {
    True -> Some(truncate(value))
    False -> None
  }
}

fn create_validity(
  revision: ToolRevision,
  query: CatalogQuery,
  lifetime: Option(Int),
) -> CatalogValidity {
  case lifetime {
    Some(milliseconds) if milliseconds > 0 ->
      build_validity(revision, query, milliseconds)
    _ -> UseOnce
  }
}

fn build_validity(
  revision: ToolRevision,
  query: CatalogQuery,
  milliseconds: Int,
) -> CatalogValidity {
  let parameters = get_catalog_parameters(query)
  // MCP forbids reusing results of requests with multi-round inputs.
  case
    has_key(parameters, "inputResponses"),
    has_key(parameters, "requestState")
  {
    False, False -> Reusable(revision, query.audience, parameters, milliseconds)
    _, _ -> UseOnce
  }
}

fn require_complete(value: String) -> Decoder(Nil) {
  case value {
    "complete" -> success(Nil)
    _ -> failure(Nil, expected: "complete result")
  }
}

fn require_scope(value: String, previous: Option(String)) -> Decoder(String) {
  case value, previous {
    "private", None | "private", Some("private") -> success(value)
    "public", None | "public", Some("public") -> success(value)
    _, None -> failure("", expected: "public or private cache scope")
    _, Some(_) -> failure("", expected: "original cache scope")
  }
}

fn build_offer() -> Decoder(ToolOffer) {
  use name <- field("name", string)
  use schema <- field("inputSchema", build_input_schema())
  use fields <- then(dict(string, dynamic))
  let metadata = fields |> delete("name") |> delete("inputSchema")
  success(ToolOffer(name, schema, metadata))
}

fn build_input_schema() -> Decoder(Dict(String, Dynamic)) {
  use _kind <- field("type", then(string, require_object))
  dict(string, dynamic)
}

fn require_object(value: String) -> Decoder(Nil) {
  case value {
    "object" -> success(Nil)
    _ -> failure(Nil, expected: "object input schema")
  }
}

fn parse_discovery(
  payload: Dict(String, Dynamic),
  version: String,
) -> Protocol {
  handle_result(properties(list.map(to_list(payload), build_property)), version)
}

fn handle_result(value: Dynamic, version: String) -> Protocol {
  case run(value, build_discovery()) {
    Ok(#("complete", versions, "public"))
    | Ok(#("complete", versions, "private")) -> match_version(versions, version)
    Error(errors) -> InvalidDiscovery(errors)
    Ok(_) -> Inconclusive
  }
}

fn build_property(entry: #(String, Dynamic)) -> #(Dynamic, Dynamic) {
  #(dynamic_string(entry.0), entry.1)
}

fn build_discovery() -> Decoder(#(String, List(String), String)) {
  use kind <- field("resultType", string)
  use supported <- field("supportedVersions", list(string))
  use _capabilities <- field("capabilities", dict(string, dynamic))
  use _instructions <- optional_field(
    "instructions",
    None,
    decode_map(string, Some),
  )
  use _metadata <- optional_field(
    "_meta",
    None,
    decode_map(dict(string, dynamic), Some),
  )
  use _ttl <- field("ttlMs", build_lifetime())
  use scope <- field("cacheScope", string)
  success(#(kind, supported, scope))
}

fn match_version(versions: List(String), version: String) -> Protocol {
  case contains(versions, version) {
    True -> Modern(version, versions)
    False -> VersionRequired(versions)
  }
}

fn get_catalog_use(call: Call, state: State) -> CatalogUse {
  case call.method, state.protocol {
    "tools/list", Modern(..) -> Listing(state.stamp)
    "tools/call", Modern(..) -> Invocation(state.stamp)
    _, _ -> Unrelated
  }
}

fn get_current_answer(
  state: State,
  recipient: Recipient,
  answer: RawAnswer,
) -> Answer {
  case recipient.catalog, answer {
    Listing(stamp), Ok(_) if stamp != state.stamp ->
      Error(build_error(ToolListChanged, state.session.server))
    _, _ -> map_error(answer, build_error(_, state.session.server))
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
      let recipient = Recipient(reply, get_catalog_use(call, state))
      let requests = insert(state.requests, call.id, Some(recipient))
      send(
        state.outbound,
        Outbound(state.session, call.id, serialize_call(call), True),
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
    Request(id, "sampling/createMessage", params) ->
      route_peer(state, id, "sampling/createMessage", params)
    Request(id, "roots/list", params) ->
      route_peer(state, id, "roots/list", params)
    Request(id, "elicitation/create", params) ->
      route_elicitation(state, id, params)
    Request(id, method, params) -> #(state, Ok(PeerRequest(id, method, params)))
    Notice("notifications/tools/list_changed", params) -> #(
      State(..state, stamp: new_reference()),
      Ok(Notification("notifications/tools/list_changed", params)),
    )
    Notice(method, params) -> #(state, Ok(Notification(method, params)))
    Response(id, answer) -> route_response(state, id, answer)
  }
}

fn route_response(
  state: State,
  id: RpcId,
  answer: RawAnswer,
) -> #(State, Result(Incoming, Error(AgentError))) {
  case get(state.requests, id) {
    Ok(Some(recipient)) -> {
      let protocol =
        handle_handshake(state, id, Observation(answer, SharedWire))
      send(recipient.caller, get_current_answer(state, recipient, answer))
      #(
        State(
          ..state,
          protocol:,
          capabilities: get_peer_capabilities(state, protocol, answer),
          requests: insert(state.requests, id, None),
        ),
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
  serialize_request(call.id, call.method, call.params)
}

fn handle_claim(
  state: State,
  id: RpcId,
  worker: Pid,
  reply: Subject(Result(Exchange, Error(AgentError))),
) -> State {
  case get(state.requests, id) {
    Ok(Some(recipient)) ->
      handle_pending_claim(
        State(..state, requests: insert(state.requests, id, None)),
        id,
        worker,
        reply,
        recipient,
      )
    Ok(None) | Error(Nil) -> {
      send(
        reply,
        Error(build_error(UnmatchedResponse(id), state.session.server)),
      )
      state
    }
  }
}

fn handle_pending_claim(
  state: State,
  id: RpcId,
  worker: Pid,
  reply: Subject(Result(Exchange, Error(AgentError))),
  recipient: Recipient,
) -> State {
  case recipient.catalog {
    Invocation(stamp) | Listing(stamp) if stamp != state.stamp -> {
      let reason = build_error(ToolListChanged, state.session.server)
      send(recipient.caller, Error(reason))
      send(reply, Error(reason))
      state
    }
    _ -> {
      let watch = monitor(worker)
      send(
        reply,
        Ok(Exchange(watch, recipient, id, is_probe(state.protocol, id))),
      )
      State(..state, posts: insert(state.posts, watch, #(id, recipient.caller)))
    }
  }
}

fn handle_finish(
  state: State,
  claim: Exchange,
  observation: Observation,
  reply: Subject(Result(Nil, Error(AgentError))),
) -> State {
  let protocol = handle_handshake(state, claim.id, observation)
  let answer = get_current_answer(state, claim.recipient, observation.answer)
  demonitor_process(claim.watch)
  send(claim.recipient.caller, answer)
  send(reply, case answer {
    Ok(_) -> Ok(Nil)
    Error(reason) -> Error(reason)
  })
  State(
    ..state,
    protocol:,
    capabilities: get_peer_capabilities(state, protocol, observation.answer),
    posts: delete(state.posts, claim.watch),
  )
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
  let protocol = case get(state.posts, watch) {
    Ok(#(id, caller)) -> {
      let reason = PostInterrupted(id)
      send(caller, Error(build_error(reason, state.session.server)))
      handle_handshake(state, id, Observation(Error(reason), NoEvidence))
    }
    Error(Nil) -> state.protocol
  }
  State(..state, protocol:, posts: delete(state.posts, watch))
}

fn run_exchange(
  outbound: Outbound,
  transport: HttpTransport(stream),
  discover: Bool,
) -> Observation {
  case run_guarded(run_http, #(outbound, discover), transport) {
    Ok(reply) -> reply
    Error(reason) -> Observation(Error(PostFailed(reason)), NoEvidence)
  }
}

fn run_http(
  exchange: #(Outbound, Bool),
  transport: HttpTransport(stream),
) -> Observation {
  let #(outbound, discover) = exchange
  let request =
    Post(
      outbound.document,
      "application/json",
      "application/json, text/event-stream",
    )
  case transport.send_post(request) {
    Error(reason) -> Observation(Error(reason), NoEvidence)
    Ok(response) -> handle_http(outbound.id, response, transport, discover)
  }
}

fn handle_http(
  id: RpcId,
  response: HttpResponse(stream),
  transport: HttpTransport(stream),
  discover: Bool,
) -> Observation {
  case discover, response.status {
    True, 400 -> load_rejection(id, response, transport)
    _, _ -> handle_standard(id, response, transport)
  }
}

fn handle_standard(
  id: RpcId,
  response: HttpResponse(stream),
  transport: HttpTransport(stream),
) -> Observation {
  let success = response.status >= 200 && response.status < 300
  Observation(route_body(id, response, transport, success), HttpReply)
}

fn load_rejection(
  id: RpcId,
  response: HttpResponse(stream),
  transport: HttpTransport(stream),
) -> Observation {
  case load_document(response.body, transport, []) {
    Error(reason) ->
      Observation(Error(RejectedPost(response.status, reason)), NoEvidence)
    Ok(document) -> {
      let result = parse_packet(document) |> try(validate_response(_, id))
      Observation(validate_status(result, response, False), HttpRejection)
    }
  }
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

fn start_child(
  server: StdioServer(settings, resource),
  context: LaunchContext,
) -> Nil {
  let scope = Scope(get_organization(context.actor), context.run)
  case open_sandbox(server.inside, scope:) {
    Error(reason) -> send(context.ready, Error(reason))
    Ok(backend) ->
      start_channel(server, Channel(backend, context, new_subject()))
  }
}

fn start_channel(
  server: StdioServer(settings, resource),
  channel: Channel,
) -> Nil {
  let output = new_subject()
  let command = Launch(server.command, server.arguments, output)
  let launched = new_subject()
  let owner = monitor(channel.context.owner)
  let selector =
    new_selector()
    |> select_map(launched, Started)
    |> select_specific_monitor(owner, Abandoned)
  let _launcher = spawn(fn() { run_launch(channel, command, launched) })
  let result = selector_receive_forever(selector)
  demonitor_process(owner)
  handle_launch(result, channel, server.name, output)
}

fn run_launch(channel: Channel, command: StdioOperation, reply: Closed) -> Nil {
  send(reply, run_child_operation(channel, command))
}

fn handle_launch(
  result: Startup,
  channel: Channel,
  name: String,
  output: Subject(ChildOutput),
) -> Nil {
  case result {
    Started(Ok(Nil)) -> run_channel(name, channel, output)
    Started(Error(reason)) -> handle_refusal(channel, reason)
    Abandoned(_) -> stop_channel(channel, Ended)
  }
}

fn handle_refusal(channel: Channel, reason: Error(AgentError)) -> Nil {
  stop_channel(channel, Ended)
  send(channel.context.ready, Error(reason))
}

fn run_child_operation(
  channel: Channel,
  operation: StdioOperation,
) -> Result(Nil, Error(AgentError)) {
  let context = channel.context
  run_operation(
    channel.backend,
    Operation(context.run, context.actor, operation),
  )
}

fn stop_channel(channel: Channel, status: End) -> Nil {
  let cleanup = close_sandbox(channel.backend)
  send(channel.context.events, StdioStopped(cleanup))
  case status {
    Requested(reply) -> send(reply, cleanup)
    Ended -> Nil
  }
}

fn run_channel(
  name: String,
  channel: Channel,
  output: Subject(ChildOutput),
) -> Nil {
  let stop = new_subject()
  let ready = new_subject()
  let signals =
    new_selector()
    |> select_map(stop, Shutdown)
    |> select_map(output, Output)
    |> select_map(channel.failures, WriteFailed)
    |> select_specific_monitor(monitor(channel.context.owner), OwnerLeft)
    |> select_specific_monitor(create_monitor(channel.backend), BackendLeft)
  let writer = spawn(fn() { start_writer(name, channel, ready) })
  let exited =
    new_selector() |> select_specific_monitor(monitor(writer), identity)
  let #(session, transport) = receive_forever(ready)
  let stream = Stream(transport, channel.context.events, channel.context.run)
  send(channel.context.ready, Ok(#(session, Stdio(name, self(), stop))))
  let status = run_reader(signals, stream, [])
  stop_session(transport)
  stop_channel(channel, status)
  let _down = selector_receive_forever(exited)
  Nil
}

fn start_writer(
  name: String,
  channel: Channel,
  ready: Subject(#(Session, Transport)),
) -> Nil {
  let #(session, transport, outgoing) = start_session(server: name)
  let selector =
    new_selector()
    |> select_map(outgoing, Document)
    |> select_specific_monitor(monitor(session.pid), Disconnected)
  send(ready, #(session, transport))
  run_writer(channel, selector)
}

fn run_writer(channel: Channel, selector: Selector(WriterSignal)) -> Nil {
  case selector_receive_forever(selector) {
    Disconnected(_) -> Nil
    Document(outgoing) -> handle_write(channel, selector, outgoing.document)
  }
}

fn handle_write(
  channel: Channel,
  selector: Selector(WriterSignal),
  document: String,
) -> Nil {
  case run_child_operation(channel, WriteLine(<<document:utf8, 10>>)) {
    Ok(Nil) -> run_writer(channel, selector)
    Error(reason) -> send(channel.failures, reason)
  }
}

fn run_reader(
  selector: Selector(StdioSignal),
  stream: Stream,
  fragments: List(BitArray),
) -> End {
  case selector_receive_forever(selector) {
    Shutdown(reply) -> Requested(reply)
    OwnerLeft(_) -> Ended
    BackendLeft(down) -> handle_end(stream, SandboxLost(down.reason))
    WriteFailed(reason) -> handle_end(stream, StdioFailed(reason))
    Output(ChildFailed(reason)) ->
      handle_end(
        stream,
        StdioFailed(
          agent_error_to_dream_error(AgentError(
            Some(stream.run),
            None,
            SandboxFailed(reason),
          )),
        ),
      )
    Output(ChildClosed) -> validate_lines(stream, fragments)
    Output(Stdout(bytes)) ->
      walk_lines(selector, stream, fragments, <<>>, bytes)
  }
}

fn handle_end(stream: Stream, event: StdioEvent) -> End {
  send(stream.events, event)
  Ended
}

fn validate_lines(stream: Stream, fragments: List(BitArray)) -> End {
  case fragments {
    [] -> Ended
    _ ->
      handle_end(
        stream,
        StdioFailed(build_error(UnfinishedLine, stream.transport.session.server)),
      )
  }
}

fn walk_lines(
  selector: Selector(StdioSignal),
  stream: Stream,
  fragments: List(BitArray),
  line: BitArray,
  bytes: BitArray,
) -> End {
  case bytes {
    <<>> -> run_reader(selector, stream, add_fragment(line, fragments))
    <<10, rest:bits>> ->
      handle_line(selector, stream, concat(reverse([line, ..fragments])), rest)
    <<byte, rest:bits>> ->
      walk_lines(selector, stream, fragments, <<line:bits, byte>>, rest)
    _ ->
      handle_end(
        stream,
        StdioFailed(build_error(
          InvalidDocument,
          stream.transport.session.server,
        )),
      )
  }
}

fn add_fragment(line: BitArray, fragments: List(BitArray)) -> List(BitArray) {
  case line {
    <<>> -> fragments
    _ -> [line, ..fragments]
  }
}

fn handle_line(
  selector: Selector(StdioSignal),
  stream: Stream,
  line: BitArray,
  rest: BitArray,
) -> End {
  let event = case parse_line(stream.transport, line) {
    Ok(message) -> Received(message)
    Error(reason) -> StdioFailed(reason)
  }
  send(stream.events, event)
  walk_lines(selector, stream, [], <<>>, rest)
}

fn parse_line(
  transport: Transport,
  line: BitArray,
) -> Result(Incoming, Error(AgentError)) {
  use text <- try(
    parse_bytes(line) |> map_error(build_error(_, transport.session.server)),
  )
  parse_document_line(transport, text)
}

fn parse_document_line(
  transport: Transport,
  text: String,
) -> Result(Incoming, Error(AgentError)) {
  case split_once(text, "\r") {
    Ok(#(document, "")) -> handle_packet(transport, document)
    Error(Nil) -> handle_packet(transport, text)
    Ok(_) -> Error(build_error(InvalidDocument, transport.session.server))
  }
}
