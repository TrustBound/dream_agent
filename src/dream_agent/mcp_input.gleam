//// Let a harness persist modern tool input requests as private decisions.
//// Keep the original action and attempt through transport changes. The
//// adapter supplies current access, answer transactions and admission.
//// No operation opens a link, grants authority or schedules another call.

import dream_agent/access.{type ServerRef, type ToolRef}
import dream_agent/decision.{type Decision, ReviewedAction}
import dream_agent/error.{type AgentError}
import dream_agent/failure.{
  type McpFailure, InputChanged, InputPending, InputUnsupported, InvalidEnvelope,
  InvalidPacket, ReusedRequest, TaskUnsupported,
}
import dream_agent/identity.{type DecisionId, type RpcId}
import dream_agent/internal/agent/authority.{get_organization}
import dream_agent/internal/mcp/inputs.{build_inputs}
import dream_agent/internal/mcp/json_rpc.{parse_document}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/mcp.{
  type Answer as PeerAnswer, type ElicitationModes, type Pending, type ToolCall,
  type ToolRevision, ElicitationModes, get_input_modes, get_server_name,
  get_tool_session, has_tasks, start_tool_call, start_tool_exchange,
}
import dream_agent/outcome.{McpFailed}
import dream_agent/question.{
  type Answer, type FormSchema, type Question, ChoiceAnswer, Declined,
  FormAnswer, FormQuestion, OpenUrlQuestion, UrlOpened, get_form_definition,
  validate_answer,
}
import dream_agent/tool.{type ToolCall as Invocation}
import dream_errors.{type Error}
import gleam/dict.{
  type Dict, from_list, get, keys, map_values, new, size, to_list, values,
}
import gleam/dynamic.{type Dynamic, properties, string as dynamic_string}
import gleam/dynamic/decode.{
  type Decoder, dynamic, field, optional_field, run, string, success,
}
import gleam/erlang/process.{type Monitor, type Selector, map_selector}
import gleam/json.{type Json, object, string as json_string, to_string}
import gleam/list.{map, try_map}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error, replace_error, try}
import gleam/set.{from_list as set_from_list, size as set_size}
import gleam/uri.{Uri, parse}

/// Registered endpoint and exact invocation. Persist across connection changes.
/// The adapter must resolve the tool revision from this server and audience.
pub type InputBinding {
  /// The invocation includes its actor, action reference, revision and attempt.
  InputBinding(server: ServerRef, tool: ToolRef, invocation: Invocation)
}

/// The durable lookup key. A wire ID alone cannot identify an action.
pub type InputKey {
  /// Preserve the ID of the request that prompted these questions.
  InputKey(binding: InputBinding, id: RpcId)
}

/// One removable private record. Store the original peer fields without
/// inspecting requestState. Preserve the distinction between absent and empty.
pub type InputRecord {
  /// Arguments retain the exact encoded values that passed authorization.
  InputRecord(
    key: InputKey,
    server: String,
    modes: ElicitationModes,
    name: String,
    arguments: Dict(String, String),
    state: Option(String),
    requests: Option(Dict(String, Dynamic)),
  )
}

/// The caller owns the monitor and selects one reply from the issuing process.
pub type Exchange {
  /// Release the monitor on receipt or abandonment.
  Exchange(
    watch: Monitor,
    replies: Selector(Result(ExchangeResult, Error(AgentError))),
  )
}

/// An input request must be journaled before the run parks.
pub type ExchangeResult {
  /// Persist the task handle before exposing it or scheduling a check.
  TaskCreated(offer: TaskOffer)
  /// Preserve other tool replies for their own decoder.
  ToolReply(fields: Dict(String, Dynamic))
  /// Private correlated peer data. Open the requested questions together.
  NeedsInput(request: InputRequest)
}

/// A task response bound to the exact negotiated tool call.
pub opaque type TaskOffer {
  TaskOffer(key: InputKey, server: String, fields: Dict(String, Dynamic))
}

/// Created only from the correlated reply and negotiated client capabilities.
pub opaque type InputRequest {
  InputRequest(record: InputRecord)
}

/// A response is data, never a permission or proof of remote success.
pub type Response {
  /// Use a checked form, URL acknowledgement or explicit refusal.
  Submitted(answer: Answer)
  /// Keep dismissal distinct from an explicit refusal.
  Dismissed
}

/// An authorized read of a single exchange. Use the effective version of
/// each committed decision after applying the harness's stale-view policy.
pub type InputSnapshot {
  /// Index both maps by the peer's original input keys.
  InputSnapshot(
    record: InputRecord,
    decisions: Dict(String, Decision(Nil)),
    replies: Dict(String, Decision(Response)),
  )
}

/// Resolve trusted schema readers and URL policy even after restart.
/// Reject unsupported or sensitive forms before displaying a question.
pub type InputPolicy {
  /// The URL callback checks the full destination without fetching it.
  InputPolicy(
    form: fn(InputKey, String, Dynamic) -> Result(FormSchema, Error(AgentError)),
    url: fn(InputKey, String, String) -> Result(Nil, Error(AgentError)),
  )
}

/// Bind callbacks to an authorized transaction. Store private bodies separately
/// from audit facts. Never substitute empty data for removed evidence.
pub type InputJournal {
  /// Open the record and decisions together. Save answers under current
  /// authority and version. Claim the complete snapshot only once, under
  /// the current owner, endpoint binding, dispatch policy and budget.
  InputJournal(
    open: fn(InputRecord, Dict(String, Question)) ->
      Result(Nil, Error(AgentError)),
    load: fn(InputKey) -> Result(InputSnapshot, Error(AgentError)),
    save: fn(InputSnapshot, String, Decision(Response)) ->
      Result(Nil, Error(AgentError)),
    claim: fn(InputSnapshot, ToolRevision, RpcId) ->
      Result(Nil, Error(AgentError)),
  )
}

/// Start the authorized original call with connection-local correlation.
/// Select once and release the returned monitor.
///
/// ### Open the original private questions <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/open_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/mcp.{type ToolCall, type ToolRevision}
/// import dream_agent/mcp_input.{
///   type Exchange, type InputBinding, type InputJournal, type InputKey,
///   type InputPolicy, type InputRequest, save_input_requests, start_input_call,
/// }
/// import dream_errors.{type Error}
///
/// pub fn ask_peer(
///   revision: ToolRevision,
///   tool: ToolCall(value),
///   binding: InputBinding,
/// ) -> Result(Exchange, Error(AgentError)) {
///   start_input_call(revision, tool, binding:)
/// }
///
/// pub fn open_questions(
///   request: InputRequest,
///   journal: InputJournal,
///   policy: InputPolicy,
/// ) -> Result(InputKey, Error(AgentError)) {
///   save_input_requests(request, journal, policy:)
/// }
/// ```
pub fn start_input_call(
  revision: ToolRevision,
  tool: ToolCall(value),
  binding binding: InputBinding,
) -> Result(Exchange, Error(AgentError)) {
  use pending <- try(start_tool_call(revision, tool))
  Ok(build_exchange(pending, revision, tool, binding))
}

/// Open all elicitation decisions with the request state in one transaction.
/// No partial question set can be used to continue the exchange.
///
/// ### Open the original private questions <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/open_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/mcp.{type ToolCall, type ToolRevision}
/// import dream_agent/mcp_input.{
///   type Exchange, type InputBinding, type InputJournal, type InputKey,
///   type InputPolicy, type InputRequest, save_input_requests, start_input_call,
/// }
/// import dream_errors.{type Error}
///
/// pub fn ask_peer(
///   revision: ToolRevision,
///   tool: ToolCall(value),
///   binding: InputBinding,
/// ) -> Result(Exchange, Error(AgentError)) {
///   start_input_call(revision, tool, binding:)
/// }
///
/// pub fn open_questions(
///   request: InputRequest,
///   journal: InputJournal,
///   policy: InputPolicy,
/// ) -> Result(InputKey, Error(AgentError)) {
///   save_input_requests(request, journal, policy:)
/// }
/// ```
pub fn save_input_requests(
  request: InputRequest,
  journal: InputJournal,
  policy policy: InputPolicy,
) -> Result(InputKey, Error(AgentError)) {
  let record = request.record
  use questions <- try(build_questions(record, policy))
  use Nil <- try(journal.open(record, questions))
  Ok(record.key)
}

/// Save a reviewed answer under the exact decision and request key.
/// The trusted writer rechecks the respondent and current version on save.
///
/// ### Save an answer and resume the same call <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/answer_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/decision.{type Decision}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/mcp.{type ToolCall, type ToolRevision}
/// import dream_agent/mcp_input.{
///   type Exchange, type InputJournal, type InputKey, type InputPolicy,
///   type Response, save_input_answer, start_continuation,
/// }
/// import dream_errors.{type Error}
///
/// pub fn answer_peer(
///   key: InputKey,
///   journal: InputJournal,
///   policy: InputPolicy,
///   input: String,
///   reply: Decision(Response),
/// ) -> Result(Nil, Error(AgentError)) {
///   save_input_answer(key, journal, policy:, input:, reply:)
/// }
///
/// pub fn continue_tool(
///   key: InputKey,
///   journal: InputJournal,
///   policy: InputPolicy,
///   revision: ToolRevision,
///   tool: ToolCall(value),
/// ) -> Result(Exchange, Error(AgentError)) {
///   start_continuation(key, journal, policy:, revision:, tool:)
/// }
/// ```
pub fn save_input_answer(
  key: InputKey,
  journal: InputJournal,
  policy policy: InputPolicy,
  input input: String,
  reply reply: Decision(Response),
) -> Result(Nil, Error(AgentError)) {
  use snapshot <- try(load_snapshot(key, journal))
  use questions <- try(build_questions(snapshot.record, policy))
  use Nil <- try(validate_questions(snapshot, questions))
  use _checked <- try(build_response(#(input, reply), questions, snapshot))
  journal.save(snapshot, input, reply)
}

/// Recover this exact invocation, validate all decisions again and claim
/// the continuation before sending. Use a fresh wire ID for each exchange.
/// Never repeat an uncertain admission without reconciling its outcome.
///
/// ### Save an answer and resume the same call <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/answer_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/decision.{type Decision}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/mcp.{type ToolCall, type ToolRevision}
/// import dream_agent/mcp_input.{
///   type Exchange, type InputJournal, type InputKey, type InputPolicy,
///   type Response, save_input_answer, start_continuation,
/// }
/// import dream_errors.{type Error}
///
/// pub fn answer_peer(
///   key: InputKey,
///   journal: InputJournal,
///   policy: InputPolicy,
///   input: String,
///   reply: Decision(Response),
/// ) -> Result(Nil, Error(AgentError)) {
///   save_input_answer(key, journal, policy:, input:, reply:)
/// }
///
/// pub fn continue_tool(
///   key: InputKey,
///   journal: InputJournal,
///   policy: InputPolicy,
///   revision: ToolRevision,
///   tool: ToolCall(value),
/// ) -> Result(Exchange, Error(AgentError)) {
///   start_continuation(key, journal, policy:, revision:, tool:)
/// }
/// ```
pub fn start_continuation(
  key: InputKey,
  journal: InputJournal,
  policy policy: InputPolicy,
  revision revision: ToolRevision,
  tool tool: ToolCall(value),
) -> Result(Exchange, Error(AgentError)) {
  use snapshot <- try(load_snapshot(key, journal))
  use Nil <- try(validate_call(snapshot.record, revision, tool))
  let current = InputRecord(..snapshot.record, modes: get_input_modes(revision))
  use questions <- try(build_questions(current, policy))
  use Nil <- try(validate_questions(snapshot, questions))
  use extra <- try(build_parameters(snapshot, questions))
  use pending <- try(start_tool_exchange(
    revision,
    tool,
    extra,
    // The router's admission hook runs after decoding and current tool authorization.
    fn() { journal.claim(snapshot, revision, tool.id) },
  ))
  Ok(build_exchange(pending, revision, tool, key.binding))
}

@internal
pub fn get_task_offer(
  offer: TaskOffer,
) -> #(InputKey, String, Dict(String, Dynamic)) {
  #(offer.key, offer.server, offer.fields)
}

fn build_exchange(
  pending: Pending,
  revision: ToolRevision,
  tool: ToolCall(value),
  binding: InputBinding,
) -> Exchange {
  let record =
    InputRecord(
      InputKey(binding, tool.id),
      get_server_name(get_tool_session(revision)),
      get_input_modes(revision),
      tool.name,
      map_values(tool.arguments, serialize_argument),
      None,
      None,
    )
  Exchange(
    pending.watch,
    map_selector(pending.replies, parse_exchange(_, record, has_tasks(revision))),
  )
}

fn serialize_argument(_key: String, value: Json) -> String {
  to_string(value)
}

fn parse_exchange(
  reply: PeerAnswer,
  record: InputRecord,
  tasks: Bool,
) -> Result(ExchangeResult, Error(AgentError)) {
  use fields <- try(reply)
  let value = properties(map(to_list(fields), build_property))
  use kind <- try(parse_value(
    value,
    field("resultType", string, success),
    record,
  ))
  route_exchange(kind, record, tasks, fields, value)
}

fn route_exchange(
  kind: String,
  record: InputRecord,
  tasks: Bool,
  fields: Dict(String, Dynamic),
  value: Dynamic,
) -> Result(ExchangeResult, Error(AgentError)) {
  case kind {
    "task" if tasks ->
      Ok(TaskCreated(TaskOffer(record.key, record.server, fields)))
    "task" -> Error(input_error(record, TaskUnsupported))
    "input_required" -> parse_inputs(value, record)
    _ -> Ok(ToolReply(fields))
  }
}

fn build_property(pair: #(String, Dynamic)) -> #(Dynamic, Dynamic) {
  #(dynamic_string(pair.0), pair.1)
}

fn parse_inputs(
  value: Dynamic,
  record: InputRecord,
) -> Result(ExchangeResult, Error(AgentError)) {
  use fields <- try(parse_value(value, build_inputs(), record))
  let requested =
    InputRecord(..record, state: fields.state, requests: fields.requests)
  Ok(NeedsInput(InputRequest(requested)))
}

fn parse_value(
  raw: Dynamic,
  decoder: Decoder(value),
  record: InputRecord,
) -> Result(value, Error(AgentError)) {
  run(raw, decoder)
  |> map_error(InvalidPacket)
  |> map_error(input_error(record, _))
}

fn input_error(record: InputRecord, reason: McpFailure) -> Error(AgentError) {
  create_error(McpFailed(record.server, reason))
}

fn build_questions(
  record: InputRecord,
  policy: InputPolicy,
) -> Result(Dict(String, Question), Error(AgentError)) {
  case record.requests {
    None -> build_state_only(record)
    Some(requests) -> {
      use pairs <- try(
        try_map(to_list(requests), parse_question(_, record, policy)),
      )
      Ok(from_list(pairs))
    }
  }
}

fn build_state_only(
  record: InputRecord,
) -> Result(Dict(String, Question), Error(AgentError)) {
  case record.state {
    None -> Error(input_error(record, InputChanged))
    Some(_) -> Ok(new())
  }
}

fn parse_question(
  pair: #(String, Dynamic),
  record: InputRecord,
  policy: InputPolicy,
) -> Result(#(String, Question), Error(AgentError)) {
  let #(key, document) = pair
  use fields <- try(parse_value(document, build_question(), record))
  use question <- try(build_prompt(fields, record, key, policy))
  Ok(#(key, question))
}

fn build_question() -> Decoder(#(String, String, String, Dynamic)) {
  use method <- field("method", string)
  use params <- field("params", dynamic)
  use message <- field("params", field("message", string, success))
  use mode <- field("params", optional_field("mode", "form", string, success))
  success(#(method, mode, message, params))
}

fn build_prompt(
  fields: #(String, String, String, Dynamic),
  record: InputRecord,
  key: String,
  policy: InputPolicy,
) -> Result(Question, Error(AgentError)) {
  case fields, record.modes {
    #("elicitation/create", "form", message, params), ElicitationModes(True, _)
    -> build_form(record, key, message, params, policy)
    #("elicitation/create", "url", message, params), ElicitationModes(_, True)
    -> build_url(record, key, message, params, policy)
    _, _ -> Error(input_error(record, InputUnsupported))
  }
}

fn build_form(
  record: InputRecord,
  key: String,
  message: String,
  params: Dynamic,
  policy: InputPolicy,
) -> Result(Question, Error(AgentError)) {
  use schema <- try(parse_value(
    params,
    field("requestedSchema", dynamic, success),
    record,
  ))
  use form <- try(policy.form(record.key, key, schema))
  use definition <- try(
    parse_document(to_string(get_form_definition(form)))
    |> map_error(input_error(record, _)),
  )
  case definition == schema {
    True -> Ok(FormQuestion(message, form))
    False -> Error(input_error(record, InputChanged))
  }
}

fn build_url(
  record: InputRecord,
  key: String,
  message: String,
  params: Dynamic,
  policy: InputPolicy,
) -> Result(Question, Error(AgentError)) {
  use url <- try(parse_value(params, field("url", string, success), record))
  use Nil <- try(validate_location(url, record))
  use Nil <- try(policy.url(record.key, key, url))
  Ok(OpenUrlQuestion(message, url))
}

fn validate_location(
  url: String,
  record: InputRecord,
) -> Result(Nil, Error(AgentError)) {
  case parse(url) {
    Ok(Uri(scheme: Some(_), ..)) -> Ok(Nil)
    Ok(Uri(scheme: None, ..)) | Error(Nil) ->
      Error(input_error(record, InvalidEnvelope))
  }
}

fn load_snapshot(
  key: InputKey,
  journal: InputJournal,
) -> Result(InputSnapshot, Error(AgentError)) {
  use snapshot <- try(journal.load(key))
  case snapshot.record.key == key {
    True -> Ok(snapshot)
    False -> Error(input_error(snapshot.record, InputChanged))
  }
}

fn validate_call(
  record: InputRecord,
  revision: ToolRevision,
  tool: ToolCall(value),
) -> Result(Nil, Error(AgentError)) {
  case tool.id == record.key.id {
    True -> Error(input_error(record, ReusedRequest(tool.id)))
    False -> validate_target(record, revision, tool)
  }
}

fn validate_target(
  record: InputRecord,
  revision: ToolRevision,
  tool: ToolCall(value),
) -> Result(Nil, Error(AgentError)) {
  let current = #(
    get_server_name(get_tool_session(revision)),
    tool.name,
    map_values(tool.arguments, serialize_argument),
  )
  case current == #(record.server, record.name, record.arguments) {
    True -> Ok(Nil)
    False -> Error(input_error(record, InputChanged))
  }
}

fn validate_questions(
  snapshot: InputSnapshot,
  questions: Dict(String, Question),
) -> Result(Nil, Error(AgentError)) {
  let decision_ids = map(values(snapshot.decisions), get_decision_id)
  let actual = set_from_list(keys(snapshot.decisions))
  let expected = set_from_list(keys(questions))
  case
    actual == expected,
    set_size(set_from_list(decision_ids)) == size(questions)
  {
    True, True -> Ok(Nil)
    _, _ -> Error(input_error(snapshot.record, InputChanged))
  }
}

fn get_decision_id(decision: Decision(Nil)) -> DecisionId {
  decision.id
}

fn build_parameters(
  snapshot: InputSnapshot,
  questions: Dict(String, Question),
) -> Result(List(#(String, Json)), Error(AgentError)) {
  use Nil <- try(require_answers(snapshot))
  use replies <- try(
    try_map(to_list(snapshot.replies), build_response(_, questions, snapshot)),
  )
  let state = get_state(snapshot.record.state)
  case snapshot.record.requests {
    None -> Ok(state)
    Some(_) -> Ok([#("inputResponses", object(replies)), ..state])
  }
}

fn get_state(state: Option(String)) -> List(#(String, Json)) {
  case state {
    None -> []
    Some(value) -> [#("requestState", json_string(value))]
  }
}

fn require_answers(snapshot: InputSnapshot) -> Result(Nil, Error(AgentError)) {
  case size(snapshot.decisions) == size(snapshot.replies) {
    True -> Ok(Nil)
    False -> Error(input_error(snapshot.record, InputPending))
  }
}

fn build_response(
  pair: #(String, Decision(Response)),
  questions: Dict(String, Question),
  snapshot: InputSnapshot,
) -> Result(#(String, Json), Error(AgentError)) {
  let #(key, reply) = pair
  let changed = input_error(snapshot.record, InputChanged)
  use question <- try(get(questions, key) |> replace_error(changed))
  use current <- try(get(snapshot.decisions, key) |> replace_error(changed))
  use Nil <- try(validate_decision(current, reply, snapshot.record))
  use answer <- try(serialize_response(question, reply.details, snapshot.record))
  Ok(#(key, answer))
}

fn validate_decision(
  current: Decision(Nil),
  reply: Decision(Response),
  record: InputRecord,
) -> Result(Nil, Error(AgentError)) {
  let call = record.key.binding.invocation
  let action = Some(ReviewedAction(call.action_ref, call.revision))
  let expected = #(
    current.id,
    current.version,
    get_organization(call.actor),
    current.assigned_to,
    action,
  )
  let actual = #(
    reply.id,
    reply.version,
    reply.organization,
    reply.assigned_to,
    reply.action,
  )
  case
    expected == actual,
    current.organization == reply.organization,
    current.action == reply.action
  {
    True, True, True -> Ok(Nil)
    _, _, _ -> Error(input_error(record, InputChanged))
  }
}

fn serialize_response(
  question: Question,
  reply: Response,
  record: InputRecord,
) -> Result(Json, Error(AgentError)) {
  case reply {
    Dismissed -> Ok(object([#("action", json_string("cancel"))]))
    Submitted(ChoiceAnswer(..)) -> Error(input_error(record, InputUnsupported))
    Submitted(Declined) -> Ok(object([#("action", json_string("decline"))]))
    Submitted(UrlOpened) -> build_submission(question, UrlOpened, [])
    Submitted(FormAnswer(values)) ->
      build_submission(question, FormAnswer(values), [#("content", values)])
  }
}

fn build_submission(
  question: Question,
  answer: Answer,
  fields: List(#(String, Json)),
) -> Result(Json, Error(AgentError)) {
  use _checked <- try(validate_answer(question, answer))
  Ok(object([#("action", json_string("accept")), ..fields]))
}
