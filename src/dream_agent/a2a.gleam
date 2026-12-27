//// A2A 1.0 peers over JSON-RPC 2.0. Keep the card,
//// transport, journal, credentials and local review policy in the harness.
//// Remote material is untrusted data, including on a successful task.

import dream_agent/action.{type ActionRef, type ActionRevision, AttemptId}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{create_run_error}
import dream_agent/failure.{
  type McpFailure, type RemoteAgentFailure, CorrelationChanged,
  InterfaceUnavailable, InvalidEnvelope, InvalidRemoteValue, MissingRemoteReply,
  RemoteEventFailure, RemoteProtocolFailure, TaskChanged, UnexpectedRemoteReply,
}
import dream_agent/identity.{
  type RemoteTaskId, type RpcId, type RunId, RemoteTaskId, TextId,
}
import dream_agent/internal/agent/authority.{get_organization}
import dream_agent/internal/mcp/json_rpc.{
  type Packet, Request as RpcRequest, Response as RpcResponse, parse_document,
  parse_packet, serialize_request,
}
import dream_agent/internal/provider/sse.{
  type Reader, create_reader, parse_frame, validate_end,
}
import dream_agent/outcome.{RemoteAgentFailed}
import dream_agent/question.{type QuestionRequest}
import dream_agent/schema.{
  type Schema, build_schema, field as input_field, string_schema,
}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolFailure, type ToolOutput, AwaitingAnswer,
  AwaitingRemoteTask, ToolFailure, text_output, tool,
}
import dream_errors.{type Error}
import dream_json/json_decoders.{optional_field_decoder}
import dream_uuid.{to_string}
import gleam/dict.{type Dict, from_list, get, insert, to_list}
import gleam/dynamic.{type Dynamic, properties, string as dynamic_string}
import gleam/dynamic/decode.{
  type Decoder, bool, dict, dynamic, field, list, optional_field, run, string,
  success,
}
import gleam/json.{
  type Json, bool as json_bool, object, preprocessed_array,
  string as json_string,
}
import gleam/list.{contains}
import gleam/option.{type Option, None, Some}
import gleam/result.{map, map_error, try}

/// Local tool metadata. A card cannot change the tool description or authority.
pub type RemoteAgentTool {
  /// Preserve this selection for recovery of the same action.
  RemoteAgentTool(name: String, card_url: String, description: String)
}

/// The JSON-RPC interface the application authorizes for this agent.
pub type Endpoint {
  /// Match the address and optional routing tenant against the card.
  Endpoint(url: String, tenant: Option(String))
}

/// The caller selects how the initial request should return.
pub type ExchangeMode {
  /// SendMessage with returnImmediately set to false.
  WaitForResult
  /// SendMessage with returnImmediately set to true.
  ReturnOnAdmission
  /// SendStreamingMessage over an advertised streaming interface.
  StreamUpdates
}

/// A task recovered from a trusted, durable observation.
pub type TaskKey {
  /// Store this independently from individual request and tool attempt IDs.
  TaskKey(
    organization: String,
    run: RunId,
    action: ActionRef,
    revision: ActionRevision,
    card_url: String,
    endpoint: Endpoint,
    id: RemoteTaskId,
    context: Option(String),
  )
}

/// Caller intent. An answer must come from a freshly authorized decision.
pub type Operation {
  /// Admit the initial send only once for an action.
  Submit(text: String, mode: ExchangeMode)
  /// Read an existing task when a stored timer or caller requests it.
  Poll(task: TaskKey)
  /// Continue on the original task using the checked answer.
  Respond(task: TaskKey, answer: String, mode: ExchangeMode)
}

/// A correlated inbound JSON-RPC call. The method and parameters are
/// untrusted until the receiving harness validates and authorizes them.
pub type Incoming {
  /// Absent parameters remain distinct from an empty object.
  Incoming(id: RpcId, method: String, params: Option(Dict(String, Dynamic)))
}

/// An encoded, correlated request for the configured interface.
pub type Request {
  /// Apply the header to this operation. Keep all credentials in the transport.
  Request(
    endpoint: Endpoint,
    version_header: #(String, String),
    id: RpcId,
    document: String,
  )
}

/// An HTTP adapter verifies response status and content type before dispatch.
pub type Response(stream) {
  /// A single JSON-RPC response document.
  Document(String)
  /// Incremental server-sent events from SendStreamingMessage.
  Events(stream)
}

/// Remote execution facts carry no local permissions or goal assessment.
pub type TaskState {
  /// The remote status is indeterminate.
  Unspecified
  /// The remote agent accepted the task.
  Submitted
  /// The remote agent is still processing the task.
  Working
  /// Ask a question selected by local policy.
  InputRequired
  /// Local policy must handle the authentication request.
  AuthRequired
  /// A completed remote execution.
  Completed
  /// The remote agent failed.
  Failed
  /// The remote task was cancelled.
  Cancelled
  /// The remote agent refused the request.
  Rejected
}

/// A correlated observation includes the full private document for recovery.
/// Persist content separately from durable task identity and audit history.
pub type Observation {
  /// A direct reply without a task.
  Direct(document: String)
  /// A task snapshot or a status change.
  Progress(task: TaskKey, state: TaskState, document: String)
  /// A piece of a task's output. Preserve append and lastChunk semantics.
  Artifact(task: TaskKey, document: String)
}

/// Supply trusted transport and journal operations through application services.
pub type Client(stream) {
  /// Recheck authority at card read, request dispatch, journal commit and output.
  /// The exchange adapter owns the response lifetime and closes it on every path.
  /// Record each observation before exposing the next one. Resolve a terminal
  /// result from the authorized journal, including earlier artifact updates.
  Client(
    endpoint: Endpoint,
    load_card: fn(ToolCall, String) -> Result(String, Error(AgentError)),
    exchange: fn(
      ToolCall,
      Request,
      fn(Response(stream)) -> Result(Observation, Error(AgentError)),
    ) -> Result(Observation, Error(AgentError)),
    read: fn(stream) -> Result(Option(#(BitArray, stream)), Error(AgentError)),
    save: fn(ToolCall, Observation) -> Result(Nil, Error(AgentError)),
    question: fn(ToolCall, Observation) ->
      Result(QuestionRequest, Error(AgentError)),
    result: fn(ToolCall, Observation) -> Result(String, Error(AgentError)),
    report: fn(Error(AgentError)) -> ToolFailure,
  )
}

type Exchange(stream) {
  Exchange(
    call: ToolCall,
    client: Client(stream),
    remote: RemoteAgentTool,
    request: Request,
    operation: Operation,
  )
}

type Pending {
  Begin
  Expect(task: TaskKey)
  Active(task: TaskKey, last: Observation)
  Ended(last: Observation)
}

type Interface {
  Interface(endpoint: Endpoint, binding: String, version: String)
}

type Card {
  Card(interfaces: List(Interface), streaming: Bool)
}

type Snapshot {
  Snapshot(id: String, context: Option(String), state: String)
}

/// Describe a tool locally. The card is read only after admission.
///
/// ### Register a remote tool <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/remote_service.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/a2a.{
///   type Client, type ExchangeMode, type RemoteAgentTool, create_remote_tool,
///   remote_agent_tool,
/// }
/// import dream_agent/tool.{type Tool}
///
/// pub fn remote_service() -> RemoteAgentTool {
///   remote_agent_tool(
///     name: "research",
///     card_url: "https://peer.example/.well-known/agent-card.json",
///     description: "Ask the research agent",
///   )
/// }
///
/// pub fn bind_remote(
///   mode: ExchangeMode,
///   client: fn(services) -> Client(stream),
/// ) -> Tool(services) {
///   create_remote_tool(remote_service(), mode:, client:)
/// }
/// ```
pub fn remote_agent_tool(
  name name: String,
  card_url card_url: String,
  description description: String,
) -> RemoteAgentTool {
  RemoteAgentTool(name, card_url, description)
}

/// Bind the application client and explicit submission mode to this tool.
/// The model supplies just the message. Endpoint, task and authority remain local.
///
/// ### Register a remote tool <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/remote_service.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/a2a.{
///   type Client, type ExchangeMode, type RemoteAgentTool, create_remote_tool,
///   remote_agent_tool,
/// }
/// import dream_agent/tool.{type Tool}
///
/// pub fn remote_service() -> RemoteAgentTool {
///   remote_agent_tool(
///     name: "research",
///     card_url: "https://peer.example/.well-known/agent-card.json",
///     description: "Ask the research agent",
///   )
/// }
///
/// pub fn bind_remote(
///   mode: ExchangeMode,
///   client: fn(services) -> Client(stream),
/// ) -> Tool(services) {
///   create_remote_tool(remote_service(), mode:, client:)
/// }
/// ```
pub fn create_remote_tool(
  remote: RemoteAgentTool,
  mode mode: ExchangeMode,
  client client: fn(services) -> Client(stream),
) -> Tool(services) {
  // The stored tool callback obtains the authorized client from application services.
  tool(
    name: remote.name,
    description: remote.description,
    input: build_input(),
    run: fn(text, call, services) {
      run_submission(text, call, remote, mode, services, client)
    },
  )
}

/// Submit, poll or answer a remote task. Persist each observation before
/// returning it. Give every exchange a fresh RPC ID, including each poll.
///
/// ### Advance a remote exchange <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/remote_exchange.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/a2a.{
///   type Client, type Observation, type Operation, run_exchange,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RpcId}
/// import dream_agent/tool.{type ToolCall}
/// import dream_errors.{type Error}
/// import snippets/remote_service.{remote_service}
///
/// pub fn remote_exchange(
///   operation: Operation,
///   call: ToolCall,
///   id: RpcId,
///   client: Client(stream),
/// ) -> Result(Observation, Error(AgentError)) {
///   run_exchange(operation, client, remote: remote_service(), call:, id:)
/// }
/// ```
pub fn run_exchange(
  operation: Operation,
  client: Client(stream),
  remote remote: RemoteAgentTool,
  call call: ToolCall,
  id id: RpcId,
) -> Result(Observation, Error(AgentError)) {
  use Nil <- try(require_scope(operation, client.endpoint, remote, call))
  use document <- try(client.load_card(call, remote.card_url))
  use Nil <- try(
    validate_card(document, client.endpoint, operation)
    |> map_error(create_fault(_, call)),
  )
  let request = build_request(operation, id, client.endpoint, call)
  let exchange = Exchange(call, client, remote, request, operation)
  // The adapter brackets this callback with its response lifetime.
  client.exchange(call, request, handle_response(_, exchange))
}

/// Parse a single A2A request without starting a session or invoking a tool.
/// Require an ID and reject repeated object keys at every depth. The
/// receiving adapter selects the method and checks its parameter schema.
/// Never log the document or forward raw decoder errors to the caller.
///
/// ### Parse an incoming A2A call <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/incoming_call.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/a2a.{type Incoming, parse_call}
/// import dream_agent/error.{type AgentError}
/// import dream_errors.{type Error}
///
/// pub fn incoming(document: String) -> Result(Incoming, Error(AgentError)) {
///   parse_call(document)
/// }
/// ```
pub fn parse_call(document: String) -> Result(Incoming, Error(AgentError)) {
  use packet <- try(parse_packet(document) |> map_error(create_call_error))
  case packet {
    RpcRequest(id, method, params) -> Ok(Incoming(id, method, params))
    _ -> Error(create_call_error(InvalidEnvelope))
  }
}

fn create_call_error(reason: McpFailure) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(
    None,
    None,
    RemoteAgentFailed(RemoteProtocolFailure(reason)),
  ))
}

fn build_input() -> Schema(String) {
  use text <- input_field(
    "message",
    string_schema(),
    "Message for the remote agent",
  )
  build_schema(text)
}

fn create_fault(
  reason: RemoteAgentFailure,
  call: ToolCall,
) -> Error(AgentError) {
  create_run_error(call.run_id, RemoteAgentFailed(reason))
}

fn require_scope(
  operation: Operation,
  endpoint: Endpoint,
  remote: RemoteAgentTool,
  call: ToolCall,
) -> Result(Nil, Error(AgentError)) {
  case operation {
    Submit(..) -> Ok(Nil)
    Poll(task) | Respond(task, ..) -> require_task(task, endpoint, remote, call)
  }
}

fn require_task(
  task: TaskKey,
  endpoint: Endpoint,
  remote: RemoteAgentTool,
  call: ToolCall,
) -> Result(Nil, Error(AgentError)) {
  let expected =
    TaskKey(
      get_organization(call.actor),
      call.run_id,
      call.action_ref,
      call.revision,
      remote.card_url,
      endpoint,
      task.id,
      task.context,
    )
  case task == expected {
    True -> Ok(Nil)
    False -> Error(create_fault(TaskChanged, call))
  }
}

fn validate_card(
  document: String,
  endpoint: Endpoint,
  operation: Operation,
) -> Result(Nil, RemoteAgentFailure) {
  use value <- try(parse_document(document) |> map_error(RemoteProtocolFailure))
  use card <- try(parse_value(value, build_card()))
  let expected = Interface(endpoint, "JSONRPC", "1.0")
  case has_interface(card, expected, operation) {
    True -> Ok(Nil)
    False -> Error(InterfaceUnavailable)
  }
}

fn has_interface(
  card: Card,
  expected: Interface,
  operation: Operation,
) -> Bool {
  case is_streaming(operation) {
    True -> card.streaming && contains(card.interfaces, expected)
    False -> contains(card.interfaces, expected)
  }
}

fn parse_value(
  value: Dynamic,
  decoder: Decoder(a),
) -> Result(a, RemoteAgentFailure) {
  run(value, decoder) |> map_error(InvalidRemoteValue)
}

fn build_card() -> Decoder(Card) {
  use interfaces <- field("supportedInterfaces", list(build_interface()))
  use streaming <- field("capabilities", build_streaming())
  success(Card(interfaces, streaming))
}

fn build_streaming() -> Decoder(Bool) {
  use streaming <- optional_field("streaming", False, bool)
  success(streaming)
}

fn build_interface() -> Decoder(Interface) {
  use url <- field("url", string)
  use tenant <- optional_field_decoder("tenant", string)
  use binding <- field("protocolBinding", string)
  use version <- field("protocolVersion", string)
  success(Interface(Endpoint(url, tenant), binding, version))
}

fn is_streaming(operation: Operation) -> Bool {
  case operation {
    Submit(_, StreamUpdates) | Respond(_, _, StreamUpdates) -> True
    _ -> False
  }
}

fn build_request(
  operation: Operation,
  id: RpcId,
  endpoint: Endpoint,
  call: ToolCall,
) -> Request {
  let #(method, params) = build_parameters(operation, call)
  let routed = add_optional(params, "tenant", endpoint.tenant)
  Request(
    endpoint,
    #("A2A-Version", "1.0"),
    id,
    serialize_request(id, method, Some(routed)),
  )
}

fn add_optional(
  fields: Dict(String, Json),
  key: String,
  value: Option(String),
) -> Dict(String, Json) {
  case value {
    Some(text) -> insert(fields, key, json_string(text))
    None -> fields
  }
}

fn build_parameters(
  operation: Operation,
  call: ToolCall,
) -> #(String, Dict(String, Json)) {
  case operation {
    Poll(task) -> #("GetTask", from_list([#("id", json_string(task.id.value))]))
    Submit(text, mode) -> build_send(text, mode, [], call)
    Respond(task, text, mode) ->
      build_send(text, mode, build_address(task), call)
  }
}

fn build_address(task: TaskKey) -> List(#(String, Json)) {
  let address = #("taskId", json_string(task.id.value))
  case task.context {
    None -> [address]
    Some(context) -> [address, #("contextId", json_string(context))]
  }
}

fn build_send(
  text: String,
  mode: ExchangeMode,
  address: List(#(String, Json)),
  call: ToolCall,
) -> #(String, Dict(String, Json)) {
  let AttemptId(id) = call.attempt
  let message =
    object([
      #("role", json_string("ROLE_USER")),
      #("messageId", json_string(to_string(id))),
      #("parts", preprocessed_array([object([#("text", json_string(text))])])),
      ..address
    ])
  let params = from_list([#("message", message)])
  case mode {
    StreamUpdates -> #("SendStreamingMessage", params)
    _ -> #(
      "SendMessage",
      insert(
        params,
        "configuration",
        object([#("returnImmediately", json_bool(mode == ReturnOnAdmission))]),
      ),
    )
  }
}

fn handle_response(
  response: Response(stream),
  exchange: Exchange(stream),
) -> Result(Observation, Error(AgentError)) {
  route_response(
    response,
    exchange,
    build_pending(exchange.operation),
    is_streaming(exchange.operation),
  )
}

fn route_response(
  response: Response(stream),
  exchange: Exchange(stream),
  pending: Pending,
  streaming: Bool,
) -> Result(Observation, Error(AgentError)) {
  case response, streaming {
    Document(document), False -> handle_document(document, exchange, pending)
    Events(stream), True ->
      load_events(stream, create_reader(), exchange, pending)
    _, _ -> Error(create_fault(UnexpectedRemoteReply, exchange.call))
  }
}

fn build_pending(operation: Operation) -> Pending {
  case operation {
    Submit(..) -> Begin
    Poll(task) | Respond(task, ..) -> Expect(task)
  }
}

fn load_events(
  stream: stream,
  reader: Reader,
  exchange: Exchange(stream),
  pending: Pending,
) -> Result(Observation, Error(AgentError)) {
  // An interrupted task can keep the HTTP connection open while waiting
  // for local input. Finish inspecting buffered bytes before yielding.
  case pending {
    Ended(Progress(_, InputRequired, _))
    | Ended(Progress(_, AuthRequired, _)) ->
      validate_stream(reader, pending, exchange.call)
    _ -> load_chunk(stream, reader, exchange, pending)
  }
}

fn load_chunk(
  stream: stream,
  reader: Reader,
  exchange: Exchange(stream),
  pending: Pending,
) -> Result(Observation, Error(AgentError)) {
  use chunk <- try(exchange.client.read(stream))
  case chunk {
    None -> validate_stream(reader, pending, exchange.call)
    Some(#(bytes, next)) -> walk_events(bytes, next, reader, exchange, pending)
  }
}

fn walk_events(
  bytes: BitArray,
  stream: stream,
  reader: Reader,
  exchange: Exchange(stream),
  pending: Pending,
) -> Result(Observation, Error(AgentError)) {
  use parsed <- try(
    parse_frame(reader, bytes)
    |> map_error(RemoteEventFailure)
    |> map_error(create_fault(_, exchange.call)),
  )
  let #(updated, event) = parsed
  case event {
    None -> load_events(stream, updated, exchange, pending)
    Some(#(frame, rest)) -> {
      use observation <- try(handle_document(frame.data, exchange, pending))
      walk_events(rest, stream, updated, exchange, build_next(observation))
    }
  }
}

fn validate_stream(
  reader: Reader,
  pending: Pending,
  call: ToolCall,
) -> Result(Observation, Error(AgentError)) {
  use Nil <- try(
    validate_end(reader)
    |> map_error(RemoteEventFailure)
    |> map_error(create_fault(_, call)),
  )
  case pending {
    Ended(last) | Active(_, last) -> Ok(last)
    _ -> Error(create_fault(MissingRemoteReply, call))
  }
}

fn build_next(observation: Observation) -> Pending {
  case observation {
    Progress(task, Working, _)
    | Progress(task, Submitted, _)
    | Progress(task, Unspecified, _)
    | Artifact(task, _) -> Active(task, observation)
    _ -> Ended(observation)
  }
}

fn handle_document(
  document: String,
  exchange: Exchange(stream),
  pending: Pending,
) -> Result(Observation, Error(AgentError)) {
  use observation <- try(
    parse_reply(document, exchange, pending)
    |> map_error(create_fault(_, exchange.call)),
  )
  use Nil <- try(exchange.client.save(exchange.call, observation))
  Ok(observation)
}

fn parse_reply(
  document: String,
  exchange: Exchange(stream),
  pending: Pending,
) -> Result(Observation, RemoteAgentFailure) {
  use packet <- try(parse_packet(document) |> map_error(RemoteProtocolFailure))
  use payload <- try(require_payload(packet, exchange.request.id))
  case exchange.operation {
    Poll(_) ->
      parse_task(
        properties(list.map(to_list(payload), build_property)),
        document,
        exchange,
        pending,
      )
    _ -> parse_event(payload, document, exchange, pending)
  }
}

fn require_payload(
  packet: Packet,
  id: RpcId,
) -> Result(Dict(String, Dynamic), RemoteAgentFailure) {
  case packet {
    RpcResponse(received, result) if received == id ->
      result |> map_error(RemoteProtocolFailure)
    _ -> Error(CorrelationChanged)
  }
}

fn parse_event(
  fields: Dict(String, Dynamic),
  document: String,
  exchange: Exchange(stream),
  pending: Pending,
) -> Result(Observation, RemoteAgentFailure) {
  case
    get(fields, "task"),
    get(fields, "message"),
    get(fields, "statusUpdate"),
    get(fields, "artifactUpdate"),
    pending
  {
    Ok(task), Error(Nil), Error(Nil), Error(Nil), Begin
    | Ok(task), Error(Nil), Error(Nil), Error(Nil), Expect(_)
    -> parse_task(task, document, exchange, pending)
    Error(Nil), Ok(message), Error(Nil), Error(Nil), Begin ->
      parse_message(message, document)
    Error(Nil), Error(Nil), Ok(update), Error(Nil), Active(task, _) ->
      parse_update(update, document, task)
    Error(Nil), Error(Nil), Error(Nil), Ok(artifact), Active(task, _) ->
      parse_artifact(artifact, document, task)
    _, _, _, _, _ -> Error(UnexpectedRemoteReply)
  }
}

fn build_property(field: #(String, Dynamic)) -> #(Dynamic, Dynamic) {
  #(dynamic_string(field.0), field.1)
}

fn parse_task(
  value: Dynamic,
  document: String,
  exchange: Exchange(stream),
  pending: Pending,
) -> Result(Observation, RemoteAgentFailure) {
  use snapshot <- try(parse_value(value, build_snapshot()))
  use state <- try(parse_state(snapshot.state))
  let call = exchange.call
  let task =
    TaskKey(
      get_organization(call.actor),
      call.run_id,
      call.action_ref,
      call.revision,
      exchange.remote.card_url,
      exchange.request.endpoint,
      RemoteTaskId(snapshot.id),
      snapshot.context,
    )
  use checked <- try(require_snapshot(task, pending))
  Ok(Progress(checked, state, document))
}

fn require_snapshot(
  task: TaskKey,
  pending: Pending,
) -> Result(TaskKey, RemoteAgentFailure) {
  case pending {
    Expect(expected) -> validate_key(expected, task.id, task.context)
    _ -> Ok(task)
  }
}

fn validate_key(
  task: TaskKey,
  id: RemoteTaskId,
  context: Option(String),
) -> Result(TaskKey, RemoteAgentFailure) {
  case task.id == id, task.context, context {
    True, None, _ -> Ok(TaskKey(..task, context:))
    True, _, None -> Ok(task)
    True, Some(a), Some(b) if a == b -> Ok(task)
    _, _, _ -> Error(TaskChanged)
  }
}

fn build_snapshot() -> Decoder(Snapshot) {
  use id <- field("id", string)
  use context <- optional_field_decoder("contextId", string)
  use state <- field("status", build_state())
  success(Snapshot(id, context, state))
}

fn build_state() -> Decoder(String) {
  use state <- field("state", string)
  success(state)
}

fn parse_state(state: String) -> Result(TaskState, RemoteAgentFailure) {
  case state {
    "TASK_STATE_UNSPECIFIED" -> Ok(Unspecified)
    "TASK_STATE_SUBMITTED" -> Ok(Submitted)
    "TASK_STATE_WORKING" -> Ok(Working)
    "TASK_STATE_COMPLETED" -> Ok(Completed)
    "TASK_STATE_INPUT_REQUIRED" -> Ok(InputRequired)
    "TASK_STATE_AUTH_REQUIRED" -> Ok(AuthRequired)
    "TASK_STATE_CANCELED" -> Ok(Cancelled)
    "TASK_STATE_REJECTED" -> Ok(Rejected)
    "TASK_STATE_FAILED" -> Ok(Failed)
    _ -> Error(UnexpectedRemoteReply)
  }
}

fn parse_update(
  value: Dynamic,
  document: String,
  task: TaskKey,
) -> Result(Observation, RemoteAgentFailure) {
  use checked <- try(require_event(value, task))
  use name <- try(parse_value(value, build_update()))
  use state <- try(parse_state(name))
  Ok(Progress(checked, state, document))
}

fn build_update() -> Decoder(String) {
  use state <- field("status", build_state())
  success(state)
}

fn require_event(
  value: Dynamic,
  task: TaskKey,
) -> Result(TaskKey, RemoteAgentFailure) {
  use address <- try(parse_value(value, build_event()))
  validate_key(task, RemoteTaskId(address.0), Some(address.1))
}

fn build_event() -> Decoder(#(String, String)) {
  use id <- field("taskId", string)
  use context <- field("contextId", string)
  success(#(id, context))
}

fn parse_artifact(
  value: Dynamic,
  document: String,
  task: TaskKey,
) -> Result(Observation, RemoteAgentFailure) {
  use checked <- try(require_event(value, task))
  use Nil <- try(parse_value(value, build_artifact()))
  Ok(Artifact(checked, document))
}

fn build_artifact() -> Decoder(Nil) {
  use info <- field("artifact", build_parts("artifactId"))
  success(info)
}

fn build_parts(key: String) -> Decoder(Nil) {
  use _id <- field(key, string)
  use _parts <- field("parts", list(dict(string, dynamic)))
  success(Nil)
}

fn parse_message(
  value: Dynamic,
  document: String,
) -> Result(Observation, RemoteAgentFailure) {
  use message <- try(parse_value(value, build_message()))
  case message {
    #("ROLE_AGENT", None) -> Ok(Direct(document))
    _ -> Error(UnexpectedRemoteReply)
  }
}

fn build_message() -> Decoder(#(String, Option(String))) {
  use task <- optional_field_decoder("taskId", string)
  use role <- field("role", string)
  use _context <- field("contextId", string)
  use _id <- field("messageId", string)
  use _parts <- field("parts", list(dict(string, dynamic)))
  success(#(role, task))
}

fn run_submission(
  text: String,
  call: ToolCall,
  remote: RemoteAgentTool,
  mode: ExchangeMode,
  services: services,
  load_client: fn(services) -> Client(stream),
) -> Result(ToolOutput, ToolFailure) {
  let client = load_client(services)
  let AttemptId(attempt) = call.attempt
  use observation <- try(
    run_exchange(
      Submit(text, mode),
      client,
      remote:,
      call:,
      id: TextId(to_string(attempt)),
    )
    |> map_error(client.report),
  )
  handle_observation(observation, call, client)
}

fn handle_observation(
  observation: Observation,
  call: ToolCall,
  client: Client(stream),
) -> Result(ToolOutput, ToolFailure) {
  case observation {
    Direct(_) | Progress(_, Completed, _) ->
      client.result(call, observation)
      |> map(text_output)
      |> map_error(client.report)
    Progress(_, InputRequired, _) | Progress(_, AuthRequired, _) ->
      client.question(call, observation)
      |> map(AwaitingAnswer)
      |> map_error(client.report)
    Progress(_, Failed, _)
    | Progress(_, Cancelled, _)
    | Progress(_, Rejected, _) ->
      Error(ToolFailure("Remote task ended without a result"))
    Progress(task, _, _) | Artifact(task, _) ->
      Ok(AwaitingRemoteTask(task.card_url, task.id))
  }
}
