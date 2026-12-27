//// Recover an MCP task from a committed tool attempt. A task handle is
//// private transport evidence. It never replaces the action reference.

import dream_agent/action.{type ActionRef, type ActionRevision, type AttemptId}
import dream_agent/error.{type AgentError}
import dream_agent/failure.{
  type McpFailure, InvalidEnvelope, InvalidPacket, InvalidPollInterval,
  ReusedRequest, TaskBindingChanged, TaskUnavailable, TaskUnsupported,
}
import dream_agent/identity.{type RemoteTaskId, type RpcId, RemoteTaskId}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/mcp.{
  type Answer, type ToolRevision, Call, get_server_name, get_tool_session,
  has_tasks, start_task_exchange,
}
import dream_agent/mcp_input.{type InputKey, type TaskOffer, get_task_offer}
import dream_agent/outcome.{McpFailed}
import dream_errors.{type Error}
import dream_json/json_decoders.{nullable_field_decoder}
import gleam/dict.{type Dict, from_list, get, to_list}
import gleam/dynamic.{type Dynamic, properties, string as dynamic_string}
import gleam/dynamic/decode.{
  type DecodeError, type Decoder, dict, dynamic, field, float, int,
  map as decode_map, one_of, run, string, success,
}
import gleam/erlang/process.{type Monitor, type Selector, map_selector}
import gleam/float.{floor, truncate}
import gleam/json.{string as json_string}
import gleam/list.{map}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error, try}
import gleam/time/duration.{
  type Duration, milliseconds, to_seconds_and_nanoseconds,
}
import gleam/time/timestamp.{type Timestamp, add}

/// Choose how to proceed when a server omits its polling hint.
pub type Polling {
  /// Leave the next check to the harness.
  ManualPolling
  /// Use this positive fallback when scheduling a check.
  UseCallerInterval(delay: Duration)
}

/// Bind a remote handle to the exact registered endpoint and tool attempt.
pub type TaskKey {
  /// The originating key includes the original RPC ID, actor and invocation.
  TaskKey(origin: InputKey, server: String, id: RemoteTaskId)
}

/// Status reported by the remote endpoint, independent of local cancellation.
pub type TaskStatus {
  /// The operation is still in progress.
  Working
  /// An authorized decision is needed.
  InputRequired
  /// The tool returned a result. It can still report a business failure.
  Completed
  /// The remote task ended with a protocol error.
  Failed
  /// The remote peer confirmed cancellation.
  Cancelled
}

/// Private diagnostic for the peer's optional polling suggestion.
pub type PollHint {
  /// The peer did not specify an interval.
  NoHint
  /// A positive whole number of milliseconds.
  SuggestedDelay(milliseconds: Int)
  /// The peer returned zero, a negative number or a fraction.
  InvalidDelay
  /// The peer sent a value of the wrong type.
  MalformedHint(errors: List(DecodeError))
}

/// A private snapshot. Keep the complete fields in removable content.
pub type TaskRecord {
  /// Preserve timestamps and lifetime as server evidence, never as local policy.
  TaskRecord(
    task: TaskKey,
    status: TaskStatus,
    created: String,
    updated: String,
    lifetime_ms: Option(Int),
    hint: PollHint,
    fields: Dict(String, Dynamic),
  )
}

/// A persisted observation and the scheduling decision made at receipt.
pub type TaskSnapshot {
  /// A replay reads this timestamp without adding the delay again.
  TaskSnapshot(record: TaskRecord, next: TaskStep)
}

/// A stored instruction to the trusted scheduler.
pub type TaskStep {
  /// The durable timer keeps the original absolute due time.
  PollAt(at: Timestamp)
  /// The harness explicitly schedules the next authorized read.
  ManualCheck
  /// Resolve the stored requests through the decision queue.
  AwaitInput
  /// A detailed terminal observation is available.
  Finished
}

/// The only two uses of a committed task. Check current state under lock.
pub type TaskReceipt {
  /// Continue from the saved state, including its original due time.
  Recorded(snapshot: TaskSnapshot)
  /// Keep evidence and notify authorized subscribers without resuming a run.
  EvidenceOnly
}

/// A lost response never grants authority to repeat a tool call.
pub type TaskRecovery {
  /// Reconcile the intended action through its read-only lookup.
  Reconcile(action: ActionRef, revision: ActionRevision, attempt: AttemptId)
  /// Use the recorded task rather than another tools/call.
  Known(receipt: TaskReceipt)
}

/// An authenticated transaction adapter for the exact endpoint and attempt.
/// Returned state must reflect the committed record under current authority.
pub type TaskJournal {
  /// Save the full seed and park atomically. On each poll, compare the
  /// previous observation under lock and commit the next timer or outcome.
  /// Return None only for a dispatched attempt without a recorded task.
  TaskJournal(
    load: fn(InputKey) -> Result(Option(TaskReceipt), Error(AgentError)),
    save: fn(Option(TaskSnapshot), TaskSnapshot) ->
      Result(TaskReceipt, Error(AgentError)),
    authorize: fn(TaskSnapshot, ToolRevision, RpcId) ->
      Result(Nil, Error(AgentError)),
  )
}

/// A request to read an existing task. Select once and release the monitor.
pub type Poll {
  /// Only this exchange can produce a reply for its particular snapshot.
  Poll(watch: Monitor, replies: Selector(Result(PollReply, Error(AgentError))))
}

/// Private correlated data. Save before making it visible to the scheduler.
pub opaque type PollReply {
  PollReply(previous: TaskSnapshot, fields: Dict(String, Dynamic))
}

type WireTask {
  WireTask(
    id: String,
    status: String,
    created: String,
    updated: String,
    lifetime: Option(Int),
  )
}

/// Commit the handle and the first check with the original step. Even a terminal seed needs a detailed read before releasing a result.
///
/// ### Recover a task on the same attempt <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_tasks.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RpcId}
/// import dream_agent/mcp.{type ToolRevision}
/// import dream_agent/mcp_input.{type InputKey, type TaskOffer}
/// import dream_agent/mcp_task.{
///   type Poll, type PollReply, type Polling, type TaskJournal, type TaskReceipt,
///   type TaskRecovery, load_task, save_task, save_task_poll, start_task_poll,
/// }
/// import dream_errors.{type Error}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn record_handle(
///   offer: TaskOffer,
///   store: TaskJournal,
///   policy: Polling,
///   at: Timestamp,
/// ) -> Result(TaskReceipt, Error(AgentError)) {
///   save_task(offer, store, polling: policy, received_at: at)
/// }
///
/// pub fn recover_work(
///   key: InputKey,
///   store: TaskJournal,
/// ) -> Result(TaskRecovery, Error(AgentError)) {
///   load_task(key, store)
/// }
///
/// pub fn check_state(
///   key: InputKey,
///   connection: ToolRevision,
///   store: TaskJournal,
///   id: RpcId,
/// ) -> Result(Poll, Error(AgentError)) {
///   start_task_poll(key, connection, store, id:)
/// }
///
/// pub fn record_progress(
///   reply: PollReply,
///   store: TaskJournal,
///   policy: Polling,
///   at: Timestamp,
/// ) -> Result(TaskReceipt, Error(AgentError)) {
///   save_task_poll(reply, store, polling: policy, received_at: at)
/// }
/// ```
pub fn save_task(
  offer: TaskOffer,
  journal: TaskJournal,
  polling policy: Polling,
  received_at received: Timestamp,
) -> Result(TaskReceipt, Error(AgentError)) {
  let #(origin, server, fields) = get_task_offer(offer)
  use record <- try(parse_task(origin, server, fields))
  use fallback <- try(get_fallback(policy, received, record.task.server))
  let next = build_check(record, fallback, received)
  save_observation(journal, None, TaskSnapshot(record, next))
}

/// Recover the committed observation under current authority. Reconcile an uncertain creation by action reference without sending a new tools/call.
///
/// ### Recover a task on the same attempt <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_tasks.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RpcId}
/// import dream_agent/mcp.{type ToolRevision}
/// import dream_agent/mcp_input.{type InputKey, type TaskOffer}
/// import dream_agent/mcp_task.{
///   type Poll, type PollReply, type Polling, type TaskJournal, type TaskReceipt,
///   type TaskRecovery, load_task, save_task, save_task_poll, start_task_poll,
/// }
/// import dream_errors.{type Error}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn record_handle(
///   offer: TaskOffer,
///   store: TaskJournal,
///   policy: Polling,
///   at: Timestamp,
/// ) -> Result(TaskReceipt, Error(AgentError)) {
///   save_task(offer, store, polling: policy, received_at: at)
/// }
///
/// pub fn recover_work(
///   key: InputKey,
///   store: TaskJournal,
/// ) -> Result(TaskRecovery, Error(AgentError)) {
///   load_task(key, store)
/// }
///
/// pub fn check_state(
///   key: InputKey,
///   connection: ToolRevision,
///   store: TaskJournal,
///   id: RpcId,
/// ) -> Result(Poll, Error(AgentError)) {
///   start_task_poll(key, connection, store, id:)
/// }
///
/// pub fn record_progress(
///   reply: PollReply,
///   store: TaskJournal,
///   policy: Polling,
///   at: Timestamp,
/// ) -> Result(TaskReceipt, Error(AgentError)) {
///   save_task_poll(reply, store, polling: policy, received_at: at)
/// }
/// ```
pub fn load_task(
  origin: InputKey,
  journal: TaskJournal,
) -> Result(TaskRecovery, Error(AgentError)) {
  use saved <- try(journal.load(origin))
  case saved {
    None -> {
      let call = origin.binding.invocation
      Ok(Reconcile(call.action_ref, call.revision, call.attempt))
    }
    Some(receipt) -> get_recovery(origin, receipt)
  }
}

/// Check a stored handle through a newly authorized connection. The journal must verify the registered endpoint and tool, the current observation, lease and due time or explicit manual request before sending. Use a fresh RPC ID.
///
/// ### Recover a task on the same attempt <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_tasks.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RpcId}
/// import dream_agent/mcp.{type ToolRevision}
/// import dream_agent/mcp_input.{type InputKey, type TaskOffer}
/// import dream_agent/mcp_task.{
///   type Poll, type PollReply, type Polling, type TaskJournal, type TaskReceipt,
///   type TaskRecovery, load_task, save_task, save_task_poll, start_task_poll,
/// }
/// import dream_errors.{type Error}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn record_handle(
///   offer: TaskOffer,
///   store: TaskJournal,
///   policy: Polling,
///   at: Timestamp,
/// ) -> Result(TaskReceipt, Error(AgentError)) {
///   save_task(offer, store, polling: policy, received_at: at)
/// }
///
/// pub fn recover_work(
///   key: InputKey,
///   store: TaskJournal,
/// ) -> Result(TaskRecovery, Error(AgentError)) {
///   load_task(key, store)
/// }
///
/// pub fn check_state(
///   key: InputKey,
///   connection: ToolRevision,
///   store: TaskJournal,
///   id: RpcId,
/// ) -> Result(Poll, Error(AgentError)) {
///   start_task_poll(key, connection, store, id:)
/// }
///
/// pub fn record_progress(
///   reply: PollReply,
///   store: TaskJournal,
///   policy: Polling,
///   at: Timestamp,
/// ) -> Result(TaskReceipt, Error(AgentError)) {
///   save_task_poll(reply, store, polling: policy, received_at: at)
/// }
/// ```
pub fn start_task_poll(
  origin: InputKey,
  revision: ToolRevision,
  journal: TaskJournal,
  id id: RpcId,
) -> Result(Poll, Error(AgentError)) {
  let server = get_server_name(get_tool_session(revision))
  use recovered <- try(load_task(origin, journal))
  use snapshot <- try(require_task(recovered, server))
  use Nil <- try(validate_poll(snapshot, revision, id))
  use Nil <- try(journal.authorize(snapshot, revision, id))
  let params =
    from_list([#("taskId", json_string(snapshot.record.task.id.value))])
  let pending =
    start_task_exchange(revision, Call(id, "tasks/get", Some(params)))
  Ok(Poll(
    pending.watch,
    map_selector(pending.replies, build_poll_reply(_, snapshot)),
  ))
}

/// Commit the correlated observation against its predecessor. A cancelled run retains late evidence without advancing execution. A finished task still requires ordinary result validation before use.
///
/// ### Recover a task on the same attempt <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mcp_tasks.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/identity.{type RpcId}
/// import dream_agent/mcp.{type ToolRevision}
/// import dream_agent/mcp_input.{type InputKey, type TaskOffer}
/// import dream_agent/mcp_task.{
///   type Poll, type PollReply, type Polling, type TaskJournal, type TaskReceipt,
///   type TaskRecovery, load_task, save_task, save_task_poll, start_task_poll,
/// }
/// import dream_errors.{type Error}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn record_handle(
///   offer: TaskOffer,
///   store: TaskJournal,
///   policy: Polling,
///   at: Timestamp,
/// ) -> Result(TaskReceipt, Error(AgentError)) {
///   save_task(offer, store, polling: policy, received_at: at)
/// }
///
/// pub fn recover_work(
///   key: InputKey,
///   store: TaskJournal,
/// ) -> Result(TaskRecovery, Error(AgentError)) {
///   load_task(key, store)
/// }
///
/// pub fn check_state(
///   key: InputKey,
///   connection: ToolRevision,
///   store: TaskJournal,
///   id: RpcId,
/// ) -> Result(Poll, Error(AgentError)) {
///   start_task_poll(key, connection, store, id:)
/// }
///
/// pub fn record_progress(
///   reply: PollReply,
///   store: TaskJournal,
///   policy: Polling,
///   at: Timestamp,
/// ) -> Result(TaskReceipt, Error(AgentError)) {
///   save_task_poll(reply, store, polling: policy, received_at: at)
/// }
/// ```
pub fn save_task_poll(
  reply: PollReply,
  journal: TaskJournal,
  polling policy: Polling,
  received_at received: Timestamp,
) -> Result(TaskReceipt, Error(AgentError)) {
  let old = reply.previous.record
  let task = old.task
  use record <- try(parse_task(task.origin, task.server, reply.fields))
  use Nil <- try(validate_update(old, record))
  use fallback <- try(get_fallback(policy, received, record.task.server))
  use next <- try(get_task_step(record, fallback, received))
  save_observation(journal, Some(reply.previous), TaskSnapshot(record, next))
}

fn task_error(server: String, reason: McpFailure) -> Error(AgentError) {
  create_error(McpFailed(server, reason))
}

fn build_property(pair: #(String, Dynamic)) -> #(Dynamic, Dynamic) {
  #(dynamic_string(pair.0), pair.1)
}

fn build_task_decoder() -> Decoder(WireTask) {
  use id <- field("taskId", string)
  use status <- field("status", string)
  use created <- field("createdAt", string)
  use updated <- field("lastUpdatedAt", string)
  use lifetime <- nullable_field_decoder("ttlMs", int)
  success(WireTask(id, status, created, updated, lifetime))
}

fn parse_task(
  origin: InputKey,
  server: String,
  fields: Dict(String, Dynamic),
) -> Result(TaskRecord, Error(AgentError)) {
  let value = properties(map(to_list(fields), build_property))
  use wire <- try(
    run(value, build_task_decoder())
    |> map_error(InvalidPacket)
    |> map_error(task_error(server, _)),
  )
  use status <- try(parse_status(wire.status, server))
  let key = TaskKey(origin, server, RemoteTaskId(wire.id))
  Ok(TaskRecord(
    key,
    status,
    wire.created,
    wire.updated,
    wire.lifetime,
    get_hint(fields),
    fields,
  ))
}

fn parse_status(
  value: String,
  server: String,
) -> Result(TaskStatus, Error(AgentError)) {
  case value {
    "working" -> Ok(Working)
    "input_required" -> Ok(InputRequired)
    "completed" -> Ok(Completed)
    "failed" -> Ok(Failed)
    "cancelled" -> Ok(Cancelled)
    _ -> Error(task_error(server, InvalidEnvelope))
  }
}

fn get_recovery(
  origin: InputKey,
  receipt: TaskReceipt,
) -> Result(TaskRecovery, Error(AgentError)) {
  case receipt {
    Recorded(snapshot) if snapshot.record.task.origin != origin ->
      Error(task_error(snapshot.record.task.server, TaskBindingChanged))
    _ -> Ok(Known(receipt))
  }
}

fn require_task(
  recovered: TaskRecovery,
  server: String,
) -> Result(TaskSnapshot, Error(AgentError)) {
  case recovered {
    Known(Recorded(snapshot)) -> Ok(snapshot)
    _ -> Error(task_error(server, TaskUnavailable))
  }
}

fn validate_poll(
  snapshot: TaskSnapshot,
  revision: ToolRevision,
  id: RpcId,
) -> Result(Nil, Error(AgentError)) {
  let key = snapshot.record.task
  let server = get_server_name(get_tool_session(revision))
  use Nil <- try(validate_connection(key, server, revision, id))
  case snapshot.next {
    PollAt(_) | ManualCheck -> Ok(Nil)
    AwaitInput | Finished -> Error(task_error(server, TaskUnavailable))
  }
}

fn validate_connection(
  key: TaskKey,
  server: String,
  revision: ToolRevision,
  id: RpcId,
) -> Result(Nil, Error(AgentError)) {
  case has_tasks(revision), key.server == server, key.origin.id == id {
    False, _, _ -> Error(task_error(server, TaskUnsupported))
    _, False, _ -> Error(task_error(server, TaskBindingChanged))
    _, _, True -> Error(task_error(server, ReusedRequest(id)))
    _, _, _ -> Ok(Nil)
  }
}

fn build_poll_reply(
  reply: Answer,
  previous: TaskSnapshot,
) -> Result(PollReply, Error(AgentError)) {
  use fields <- try(reply)
  let value = properties(map(to_list(fields), build_property))
  let server = previous.record.task.server
  use kind <- try(
    run(value, field("resultType", string, success))
    |> map_error(InvalidPacket)
    |> map_error(task_error(server, _)),
  )
  case kind {
    "complete" -> Ok(PollReply(previous, fields))
    _ -> Error(task_error(server, InvalidEnvelope))
  }
}

fn validate_update(
  old: TaskRecord,
  current: TaskRecord,
) -> Result(Nil, Error(AgentError)) {
  case old.task == current.task, old.created == current.created {
    True, True -> Ok(Nil)
    _, _ -> Error(task_error(old.task.server, TaskBindingChanged))
  }
}

fn get_task_step(
  record: TaskRecord,
  fallback: TaskStep,
  received: Timestamp,
) -> Result(TaskStep, Error(AgentError)) {
  case record.status {
    Working -> Ok(build_check(record, fallback, received))
    InputRequired -> require_payload(record, "inputRequests", AwaitInput)
    Completed -> require_payload(record, "result", Finished)
    Failed -> require_payload(record, "error", Finished)
    Cancelled -> Ok(Finished)
  }
}

fn require_payload(
  record: TaskRecord,
  name: String,
  next: TaskStep,
) -> Result(TaskStep, Error(AgentError)) {
  let value = properties(map(to_list(record.fields), build_property))
  use _ <- try(
    run(value, field(name, dict(string, dynamic), success))
    |> map_error(InvalidPacket)
    |> map_error(task_error(record.task.server, _)),
  )
  Ok(next)
}

fn save_observation(
  journal: TaskJournal,
  previous: Option(TaskSnapshot),
  next: TaskSnapshot,
) -> Result(TaskReceipt, Error(AgentError)) {
  use receipt <- try(journal.save(previous, next))
  case receipt {
    Recorded(saved) if saved != next ->
      Error(task_error(next.record.task.server, TaskBindingChanged))
    _ -> Ok(receipt)
  }
}

fn get_fallback(
  policy: Polling,
  received: Timestamp,
  server: String,
) -> Result(TaskStep, Error(AgentError)) {
  case policy {
    ManualPolling -> Ok(ManualCheck)
    UseCallerInterval(delay) -> build_interval(delay, received, server)
  }
}

fn build_interval(
  delay: Duration,
  received: Timestamp,
  server: String,
) -> Result(TaskStep, Error(AgentError)) {
  // Duration.compare orders magnitudes. Preserve the sign and sub-millisecond precision.
  let #(seconds, nanos) = to_seconds_and_nanoseconds(delay)
  case seconds * 1_000_000_000 + nanos > 0 {
    True -> Ok(PollAt(add(received, delay)))
    False -> Error(task_error(server, InvalidPollInterval))
  }
}

fn build_check(
  record: TaskRecord,
  fallback: TaskStep,
  received: Timestamp,
) -> TaskStep {
  case record.hint {
    SuggestedDelay(ms) -> PollAt(add(received, milliseconds(ms)))
    NoHint | InvalidDelay | MalformedHint(_) -> fallback
  }
}

fn get_hint(fields: Dict(String, Dynamic)) -> PollHint {
  case get(fields, "pollIntervalMs") {
    Error(Nil) -> NoHint
    Ok(value) -> parse_hint(value)
  }
}

fn parse_hint(value: Dynamic) -> PollHint {
  let decoder =
    one_of(decode_map(int, get_integer_hint), or: [
      decode_map(float, get_float_hint),
    ])
  case run(value, decoder) {
    Ok(hint) -> hint
    Error(errors) -> MalformedHint(errors)
  }
}

fn get_integer_hint(ms: Int) -> PollHint {
  case ms > 0 {
    True -> SuggestedDelay(ms)
    False -> InvalidDelay
  }
}

fn get_float_hint(ms: Float) -> PollHint {
  case floor(ms) == ms {
    True -> get_integer_hint(truncate(ms))
    False -> InvalidDelay
  }
}
