//// Rebuild model input from one audience-scoped journal read. The trusted
//// store supplies the current source permissions and full provenance. Only
//// use the result for the request that performed this read.

import dream_access.{
  type AudienceAccess, type ReaderAccess, AllRows, NoAudience, OwnedRows,
  SharedAccess,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/identity.{type RunId, type SessionId}
import dream_agent/internal/agent/authority.{get_organization}
import dream_agent/message.{
  type AssistantPart, type Message, type ProviderData, type ResultPart,
  type ToolOutcome, type ToolResult, type UserPart, AssistantMessage,
  AssistantText, ProviderItem, Reasoning, ToolResult, ToolResultMessage, ToolUse,
  UserMessage,
}
import dream_agent/outcome.{AmbiguousToolCalls, HistoryDenied}
import dream_agent/provider.{
  type Admission, type AttemptResult, type CachePolicy, type Model,
  type ModelAttempt, type ModelEvent, type ModelRequest, type Provider,
  type ProviderState, ModelAttempt, ModelRequest, NoCache, NotAdmitted,
  run_attempt,
}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}
import gleam/erlang/process.{type Subject}
import gleam/json.{type Json}
import gleam/list.{
  all, append, filter, filter_map, flat_map, map, try_each, unique,
}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}
import gleam/set.{type Set, contains, from_list}

/// A durable item in its original journal, even after a fork. Give each
/// message, part and result its own stable item ID within the step.
pub type Source {
  /// Use the original sequence, never the position of a filtered item.
  Source(
    organization: String,
    session: SessionId,
    run: RunId,
    sequence: Int,
    item: Uuid,
  )
}

/// Provenance of one item. A reference alone conveys no permission.
pub type Origin {
  /// A source with no dependencies.
  Original(source: Source)
  /// Use the new ID as source. Include every transitive dependency in inputs.
  Derived(source: Source, inputs: List(Source))
  /// Missing, incomplete or unverifiable provenance is ineligible for reuse.
  Untraceable
}

/// A journal value together with its own access boundary.
pub type Sourced(item) {
  /// Keep this association through every transformation.
  Sourced(origin: Origin, value: item)
}

/// Journal entries in conversation order. Authorize both the envelope and
/// each part. Represent a completed exchange in its original call position.
pub type Entry {
  /// Includes user input and notices from other sources.
  Input(origin: Origin, parts: List(Sourced(UserPart)))
  /// A recorded assistant response and its associated observations.
  Reply(origin: Origin, parts: List(Sourced(ReplyPart)))
}

/// A reply cannot contain an unpaired call or a standalone observation.
pub type ReplyPart {
  /// Ordinary assistant text.
  Text(text: String)
  /// A private reasoning item bound to the original provider.
  Reflection(summary: String, data: ProviderData)
  /// A provider-specific item. The driver must also check adapter compatibility.
  PrivateItem(data: ProviderData)
  /// The call and its corresponding result share the same ID and tool name.
  /// The outcome's origin covers the result envelope, including private reasons.
  Exchange(
    call_id: String,
    name: String,
    arguments: Json,
    outcome: Sourced(ToolOutcome),
    parts: List(Sourced(ResultPart)),
  )
}

/// One store snapshot. Its query must admit the actor and every reader
/// together and check body availability, including for derived inputs.
pub type Selection {
  /// Readable includes only currently permitted, available source IDs.
  Selection(entries: List(Entry), readable: Set(Source))
}

/// A transient view for a single model request. Never cache as a grant.
pub opaque type History {
  /// Only permitted parts and their provenance survive.
  History(entries: List(Entry))
}

/// Compare the precise reusable portion of two adapter requests.
/// Store bytes as removable content and bind the scope to the trusted tenant.
pub type CachePrefix {
  /// Include every tool, instruction and message origin in wire order.
  CachePrefix(
    model: Model,
    policy: CachePolicy,
    scope: String,
    bytes: BitArray,
    origins: List(Origin),
  )
}

/// An authorized view of a stored continuation for a single dispatch.
pub type StateRecord {
  /// Map each source label to its full lineage in provider order. The
  /// trusted store resolves currently available sources for all readers.
  StateRecord(
    model: Model,
    state: ProviderState,
    inputs: List(Sourced(String)),
    readable: Set(Source),
  )
}

type Scope {
  Scope(organization: String, readable: Set(Source))
}

/// Ask the trusted journal adapter once for the whole current audience.
/// The adapter must enforce every reader in one query before returning any
/// content. Pass freshly evaluated Dream Access predicates on every call.
///
/// ### Read a fresh view for one model request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/authorized_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{
///   type Entry, type Selection, get_entries, get_messages, load_history,
/// }
/// import dream_agent/message.{type Message}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn authorized_input(
///   journal: journal,
///   read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
///   audience: AudienceAccess,
/// ) -> Result(#(List(Entry), List(Message)), Error(AgentError)) {
///   use view <- try(load_history(journal, read, for: audience))
///   Ok(#(get_entries(view), get_messages(view)))
/// }
/// ```
pub fn load_history(
  journal: journal,
  read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
  for audience: AudienceAccess,
) -> Result(History, Error(AgentError)) {
  use organization <- try(require_organization(audience))
  use selection <- try(read(journal, audience))
  let scope = Scope(organization, selection.readable)
  let entries = filter_map(selection.entries, find_entry(_, scope))
  use _ <- try(try_each(entries, validate_entry))
  Ok(History(entries))
}

/// Compare an existing prefix with freshly encoded authorized content.
/// Resolve current rights and source availability for every reader together.
/// A match applies only to this dispatch. Check provider expiry separately.
///
/// ### Check a cached request prefix <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/reuse_prefix.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type CachePrefix, type Source, load_cache_match}
/// import dream_errors.{type Error}
/// import gleam/set.{type Set}
///
/// pub fn reuse_prefix(
///   stored: CachePrefix,
///   current: CachePrefix,
///   audience: AudienceAccess,
///   readable: fn(List(Source), AudienceAccess) ->
///     Result(Set(Source), Error(AgentError)),
/// ) -> Result(Bool, Error(AgentError)) {
///   load_cache_match(stored, current, for: audience, read: readable)
/// }
/// ```
pub fn load_cache_match(
  stored: CachePrefix,
  current: CachePrefix,
  for audience: AudienceAccess,
  read read: fn(List(Source), AudienceAccess) ->
    Result(Set(Source), Error(AgentError)),
) -> Result(Bool, Error(AgentError)) {
  use organization <- try(require_organization(audience))
  case is_candidate(stored, current) {
    False -> Ok(False)
    True -> check_prefix(current.origins, organization, audience, read)
  }
}

/// Check a stored response against a fresh, trusted destination and audience.
/// Return no handle on incompatible or incomplete provenance. Propagate
/// storage failures. This check does not dispatch or retry a request.
///
/// ### Reauthorize a continuation <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/authorized_state.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type StateRecord, load_provider_state}
/// import dream_agent/provider.{type ModelRequest, type ProviderState}
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn authorized_state(
///   previous: ProviderState,
///   destination: ModelRequest,
///   audience: AudienceAccess,
///   read: fn(ProviderState, AudienceAccess) ->
///     Result(Option(StateRecord), Error(AgentError)),
/// ) -> Result(Option(ProviderState), Error(AgentError)) {
///   load_provider_state(previous, destination:, for: audience, read:)
/// }
/// ```
pub fn load_provider_state(
  previous: ProviderState,
  destination destination: ModelRequest,
  for audience: AudienceAccess,
  read read: fn(ProviderState, AudienceAccess) ->
    Result(Option(StateRecord), Error(AgentError)),
) -> Result(Option(ProviderState), Error(AgentError)) {
  use organization <- try(require_organization(audience))
  case is_compatible(previous, destination) {
    False -> Ok(None)
    True ->
      load_record(
        previous,
        destination.model,
        organization,
        read(previous, audience),
      )
  }
}

/// Reauthorize the full journal for a switch to another provider. Supply
/// fresh destination settings including instructions, tools and cache scope.
/// Replace messages and clear continuation state. Private reasoning and
/// provider blocks cannot cross this boundary. Keep the originals in storage.
/// This operation reads history without dispatching a request.
///
/// ### Rebuild input for a different provider <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/fallback_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Selection, load_fallback_request}
/// import dream_agent/provider.{type ModelRequest}
/// import dream_errors.{type Error}
///
/// pub fn fallback_request(
///   journal: journal,
///   read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
///   audience: AudienceAccess,
///   destination: ModelRequest,
/// ) -> Result(ModelRequest, Error(AgentError)) {
///   load_fallback_request(journal, read, for: audience, destination: destination)
/// }
/// ```
pub fn load_fallback_request(
  journal: journal,
  read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
  for audience: AudienceAccess,
  destination destination: ModelRequest,
) -> Result(ModelRequest, Error(AgentError)) {
  use history <- try(load_history(journal, read, for: audience))
  let transferable =
    History(filter_map(get_entries(history), find_portable_entry))
  Ok(
    ModelRequest(
      ..destination,
      messages: get_messages(transferable),
      state: None,
    ),
  )
}

/// Dispatch a harness-selected fallback through normal provider admission.
/// Supply a fresh attempt identity and destination settings. The harness
/// reconciles prior exposure, selects the route and records the switch.
/// Verify current authority and the exact request again during admission.
/// A failed history read never enters the gate. Return the attempt outcome
/// unchanged, including terminal failure or an uncertain finalization.
///
/// ### Admit a fallback with fresh provider input <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/fallback_dispatch.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Selection, run_fallback_attempt}
/// import dream_agent/provider.{
///   type Admission, type AttemptResult, type ModelAttempt, type ModelEvent,
///   type Provider,
/// }
/// import dream_errors.{type Error}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn fallback_dispatch(
///   destination: ModelAttempt,
///   provider: Provider,
///   admission: Admission(turn, budget),
///   journal: journal,
///   read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
///   audience: AudienceAccess,
///   events: Subject(ModelEvent),
/// ) -> AttemptResult(budget) {
///   run_fallback_attempt(
///     destination,
///     provider,
///     admission,
///     journal:,
///     read:,
///     for: audience,
///     events:,
///   )
/// }
/// ```
pub fn run_fallback_attempt(
  destination: ModelAttempt,
  provider: Provider,
  admission: Admission(turn, budget),
  journal journal: journal,
  read read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
  for audience: AudienceAccess,
  events events: Subject(ModelEvent),
) -> AttemptResult(budget) {
  let rebuilt =
    load_fallback_request(
      journal,
      read,
      for: audience,
      destination: destination.request,
    )
  case rebuilt {
    Error(reason) -> NotAdmitted(reason)
    Ok(request) ->
      run_attempt(
        ModelAttempt(destination.id, request),
        provider,
        admission,
        events:,
      )
  }
}

/// Return the surviving sourced entries for subsequent context operations.
///
/// ### Read a fresh view for one model request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/authorized_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{
///   type Entry, type Selection, get_entries, get_messages, load_history,
/// }
/// import dream_agent/message.{type Message}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn authorized_input(
///   journal: journal,
///   read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
///   audience: AudienceAccess,
/// ) -> Result(#(List(Entry), List(Message)), Error(AgentError)) {
///   use view <- try(load_history(journal, read, for: audience))
///   Ok(#(get_entries(view), get_messages(view)))
/// }
/// ```
pub fn get_entries(history: History) -> List(Entry) {
  history.entries
}

/// Convert the current view to adapter messages. Omit empty envelopes and
/// preserve each call's position and its corresponding result order.
///
/// ### Read a fresh view for one model request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/authorized_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{
///   type Entry, type Selection, get_entries, get_messages, load_history,
/// }
/// import dream_agent/message.{type Message}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn authorized_input(
///   journal: journal,
///   read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
///   audience: AudienceAccess,
/// ) -> Result(#(List(Entry), List(Message)), Error(AgentError)) {
///   use view <- try(load_history(journal, read, for: audience))
///   Ok(#(get_entries(view), get_messages(view)))
/// }
/// ```
pub fn get_messages(history: History) -> List(Message) {
  flat_map(history.entries, entry_to_messages)
}

/// Read the ordered dependency set of the visible projection. Include every
/// envelope, part, observation and transitive input once at first encounter.
///
/// ### Inspect the inputs of a derived notice <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/source_chain.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/history.{type History, type Source, get_sources}
///
/// pub fn source_chain(view: History) -> List(Source) {
///   get_sources(view)
/// }
/// ```
pub fn get_sources(history: History) -> List(Source) {
  unique(flat_map(history.entries, entry_to_sources))
}

fn entry_to_sources(entry: Entry) -> List(Source) {
  case entry {
    Input(origin, parts) ->
      append(origin_to_sources(origin), flat_map(parts, item_to_sources))
    Reply(origin, parts) ->
      append(origin_to_sources(origin), flat_map(parts, reply_to_sources))
  }
}

fn item_to_sources(item: Sourced(item)) -> List(Source) {
  origin_to_sources(item.origin)
}

fn reply_to_sources(item: Sourced(ReplyPart)) -> List(Source) {
  case item.value {
    Exchange(_, _, _, outcome, parts) ->
      append(
        item_to_sources(item),
        append(item_to_sources(outcome), flat_map(parts, item_to_sources)),
      )
    _ -> item_to_sources(item)
  }
}

fn origin_to_sources(origin: Origin) -> List(Source) {
  case origin {
    Untraceable | Derived(_, []) -> []
    Original(source) -> [source]
    Derived(source, inputs) -> [source, ..inputs]
  }
}

@internal
pub fn require_organization(
  audience: AudienceAccess,
) -> Result(String, Error(AgentError)) {
  case audience {
    NoAudience(reason) -> Error(create_denial(reason))
    SharedAccess(accountable, readers) ->
      validate_readers(readers, get_reader_organization(accountable))
  }
}

@internal
pub fn create_denial(reason: String) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, HistoryDenied(reason)))
}

fn validate_readers(
  readers: List(ReaderAccess),
  organization: String,
) -> Result(String, Error(AgentError)) {
  case all(readers, is_member(_, organization)) {
    True -> Ok(organization)
    False -> Error(create_denial("Readers belong to different organizations"))
  }
}

fn is_member(reader: ReaderAccess, organization: String) -> Bool {
  get_reader_organization(reader) == organization
}

fn get_reader_organization(reader: ReaderAccess) -> String {
  let actor = case reader {
    AllRows(actor) | OwnedRows(actor) -> actor
  }
  get_organization(actor)
}

fn is_readable(source: Source, scope: Scope) -> Bool {
  source.organization == scope.organization && contains(scope.readable, source)
}

fn has_access(origin: Origin, scope: Scope) -> Bool {
  case origin_to_sources(origin) {
    [] -> False
    [source, ..inputs] ->
      is_readable(source, scope) && all(inputs, is_dependency(_, source, scope))
  }
}

fn is_dependency(input: Source, source: Source, scope: Scope) -> Bool {
  input != source && is_readable(input, scope)
}

fn is_visible(part: Sourced(item), scope: Scope) -> Bool {
  has_access(part.origin, scope)
}

fn find_entry(entry: Entry, scope: Scope) -> Result(Entry, Nil) {
  case has_access(entry.origin, scope) {
    False -> Error(Nil)
    True -> find_visible_entry(entry, scope)
  }
}

fn find_visible_entry(entry: Entry, scope: Scope) -> Result(Entry, Nil) {
  case entry {
    Input(origin, parts) ->
      build_entry(origin, filter(parts, is_visible(_, scope)), Input)
    Reply(origin, parts) ->
      build_entry(origin, filter_map(parts, find_reply_part(_, scope)), Reply)
  }
}

fn build_entry(
  origin: Origin,
  parts: List(Sourced(item)),
  build: fn(Origin, List(Sourced(item))) -> Entry,
) -> Result(Entry, Nil) {
  case parts {
    [] -> Error(Nil)
    _ -> Ok(build(origin, parts))
  }
}

fn find_reply_part(
  part: Sourced(ReplyPart),
  scope: Scope,
) -> Result(Sourced(ReplyPart), Nil) {
  case is_visible(part, scope) {
    False -> Error(Nil)
    True -> find_observation(part, scope)
  }
}

fn find_observation(
  part: Sourced(ReplyPart),
  scope: Scope,
) -> Result(Sourced(ReplyPart), Nil) {
  case part.value {
    Exchange(id, name, arguments, outcome, parts) -> {
      use visible <- try(find_result_parts(outcome, parts, scope))
      Ok(Sourced(part.origin, Exchange(id, name, arguments, outcome, visible)))
    }
    _ -> Ok(part)
  }
}

// A truly empty result is meaningful. An entirely withheld body must
// never be presented as an observed empty result.
fn find_result_parts(
  outcome: Sourced(ToolOutcome),
  parts: List(Sourced(ResultPart)),
  scope: Scope,
) -> Result(List(Sourced(ResultPart)), Nil) {
  case is_visible(outcome, scope) {
    False -> Error(Nil)
    True -> find_visible_parts(parts, filter(parts, is_visible(_, scope)))
  }
}

fn find_visible_parts(
  original: List(Sourced(ResultPart)),
  visible: List(Sourced(ResultPart)),
) -> Result(List(Sourced(ResultPart)), Nil) {
  case original, visible {
    [_, ..], [] -> Error(Nil)
    _, _ -> Ok(visible)
  }
}

fn validate_entry(entry: Entry) -> Result(Nil, Error(AgentError)) {
  case entry {
    Input(_, _) -> Ok(Nil)
    Reply(_, parts) -> validate_calls(filter_map(parts, find_call_id))
  }
}

fn find_call_id(part: Sourced(ReplyPart)) -> Result(String, Nil) {
  case part.value {
    Exchange(id, _, _, _, _) -> Ok(id)
    _ -> Error(Nil)
  }
}

fn validate_calls(calls: List(String)) -> Result(Nil, Error(AgentError)) {
  case unique(calls) == calls {
    True -> Ok(Nil)
    False ->
      Error(
        agent_error_to_dream_error(AgentError(None, None, AmbiguousToolCalls)),
      )
  }
}

fn entry_to_messages(entry: Entry) -> List(Message) {
  case entry {
    Input(_, parts) -> [UserMessage(map(parts, get_value))]
    Reply(_, parts) ->
      build_messages(
        AssistantMessage(map(parts, part_to_assistant_part)),
        filter_map(parts, find_tool_result),
      )
  }
}

fn get_value(item: Sourced(item)) -> item {
  item.value
}

fn build_messages(reply: Message, results: List(ToolResult)) -> List(Message) {
  case results {
    [] -> [reply]
    _ -> [reply, ToolResultMessage(results)]
  }
}

fn part_to_assistant_part(part: Sourced(ReplyPart)) -> AssistantPart {
  case part.value {
    Text(text) -> AssistantText(text)
    Reflection(summary, data) -> Reasoning(summary, data)
    PrivateItem(data) -> ProviderItem(data)
    Exchange(id, name, arguments, _, _) -> ToolUse(id, name, arguments)
  }
}

fn find_tool_result(part: Sourced(ReplyPart)) -> Result(ToolResult, Nil) {
  case part.value {
    Exchange(id, name, _, outcome, parts) ->
      Ok(ToolResult(id, name, map(parts, get_value), outcome.value))
    _ -> Error(Nil)
  }
}

fn find_portable_entry(entry: Entry) -> Result(Entry, Nil) {
  case entry {
    Input(..) -> Ok(entry)
    Reply(origin, parts) ->
      build_entry(origin, filter(parts, is_portable), Reply)
  }
}

fn is_portable(part: Sourced(ReplyPart)) -> Bool {
  case part.value {
    Text(_) | Exchange(..) -> True
    PrivateItem(_) | Reflection(..) -> False
  }
}

fn is_candidate(stored: CachePrefix, current: CachePrefix) -> Bool {
  case current.policy, current.origins, current.bytes, current.scope {
    NoCache, _, _, _ | _, [], _, _ | _, _, <<>>, _ | _, _, _, "" -> False
    _, _, _, _ -> stored == current
  }
}

fn check_prefix(origins, organization, audience, read) {
  let sources = origins |> flat_map(origin_to_sources) |> unique
  let recorded = Scope(organization, from_list(sources))
  case all(origins, has_access(_, recorded)) {
    False -> Ok(False)
    True -> check_current(origins, sources, organization, audience, read)
  }
}

fn check_current(origins, sources, organization, audience, read) {
  use readable <- try(read(sources, audience))
  let scope = Scope(organization, readable)
  Ok(all(origins, has_access(_, scope)))
}

fn is_compatible(previous: ProviderState, destination: ModelRequest) -> Bool {
  case previous.cache_key, previous.response_id, previous.sources {
    "", _, _ | _, "", _ | _, _, [] -> False
    _, _, _ ->
      #(previous.provider, previous.cache_key)
      == #(destination.model.provider, destination.cache_key)
  }
}

fn load_record(previous, model, organization, result) {
  use found <- try(result)
  case found {
    None -> Ok(None)
    Some(record) -> get_verified_state(previous, model, organization, record)
  }
}

fn get_verified_state(
  previous: ProviderState,
  model,
  organization,
  record: StateRecord,
) {
  let scope = Scope(organization, record.readable)
  case
    #(record.state, record.model, map(record.inputs, get_label))
    == #(previous, model, previous.sources)
  {
    False -> Ok(None)
    True -> get_visible_state(record, scope)
  }
}

fn get_label(input: Sourced(String)) {
  input.value
}

fn get_visible_state(record: StateRecord, scope) {
  case all(record.inputs, is_visible_label(_, scope)) {
    False -> Ok(None)
    True -> Ok(Some(record.state))
  }
}

fn is_visible_label(input: Sourced(String), scope: Scope) -> Bool {
  input.value != "" && has_access(input.origin, scope)
}
