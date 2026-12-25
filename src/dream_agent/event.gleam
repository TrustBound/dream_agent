//// Typed feeds for harnesses that deliver committed events to local
//// subjects. The journal assigns each cursor and event ID. The application
//// chooses recipients and checks current access at opening and delivery.

import dream_access.{type Principal}
import dream_agent/action.{type ActionRef, type AttemptId}
import dream_agent/agent.{type Agent, validate_content}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/goal.{type GoalRef}
import dream_agent/guardrail.{OutputText}
import dream_agent/identity.{type DecisionId, type RunId}
import dream_agent/message.{type ToolOutcome}
import dream_agent/outcome.{
  type DecisionOutcome, type ExecutionSummary, type StepKind, FeedMismatch,
  HistoryDenied, SubscriberUnavailable,
}
import dream_agent/replay.{type Content}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}
import gleam/erlang/process.{
  type Name, type Pid, type Subject, send, subject_name, subject_owner,
}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

/// A committed timeline shared by the runs that contribute to it.
pub type FeedId {
  /// Always resolve the feed in the reader's organization.
  FeedId(Uuid)
}

/// Stable identity of an individual event, independent of its position.
pub type EventId {
  /// Keep the same ID across replay and live delivery.
  EventId(Uuid)
}

/// An output position in a specific feed. A local step number or an
/// accepted input position cannot replace this cursor.
pub type Cursor {
  /// Use the stored position, including gaps left by unavailable content.
  Cursor(feed: FeedId, position: Int)
}

/// The envelope alone identifies the run that produced the entry.
pub type Entry(payload) {
  /// A child ID inside a payload identifies the other run involved.
  Entry(cursor: Cursor, id: EventId, run_id: RunId, payload: payload)
}

/// Text that passed the selected agent's output checks.
/// Reader and source authorization remain separate at delivery time.
pub opaque type ReleasedText {
  /// Only the checked release path can wrap the original display value.
  ReleasedText(value: String)
}

/// Public lifecycle facts. Check every field for this audience before
/// delivery. Use only released text and approved display labels here.
pub type Update {
  /// The authorized display name of the agent.
  RunStarted(agent: String)
  /// Text released by the harness after content and source checks.
  CheckedText(text: ReleasedText)
  /// A local step number is meaningful within its producing run.
  StepFinished(sequence: Int, kind: StepKind)
  /// Work has started. No proposed arguments are included.
  ToolStarted
  /// Work ended. This alone makes no claim of success.
  ToolFinished
  /// A new question or review, with the permitted requester label.
  DecisionOpened(decision_id: DecisionId, asked_by: String)
  /// A reminder for an existing decision.
  DecisionReminder(decision_id: DecisionId)
  /// A role review moved to another reviewer group.
  DecisionEscalated(decision_id: DecisionId, to_role: String)
  /// Preserve the exact disposition, including approval with edits.
  DecisionClosed(decision_id: DecisionId, outcome: DecisionOutcome)
  /// The originating run started a child.
  AgentSpawned(child_run_id: RunId, agent_path: String)
  /// The originating run received a report from a child.
  AgentReported(child_run_id: RunId)
  /// Context was compacted at this step.
  ContextCompacted(sequence: Int)
  /// Execution is paused.
  RunWaiting
  /// Use outcome_to_summary to withhold raw output and failure details.
  RunFinished(status: ExecutionSummary)
  /// New evidence can arrive after cancellation without restarting the run.
  EvidenceRecorded(action: ActionRef)
  /// A separate evaluation was recorded for the referenced goal.
  GoalAssessed(goal: GoalRef)
}

/// Private developer observations. Protect secrets and verify diagnostic
/// access independently, including when revisiting a recorded entry.
pub type Diagnostic {
  /// Unreleased text while the provider is drafting.
  DraftDelta(text: String)
  /// An incomplete argument fragment associated with a provider call.
  ToolInputDelta(call_id: String, json_fragment: String)
  /// The disposition of a particular execution attempt.
  ToolReport(attempt: AttemptId, result: ToolOutcome)
}

/// The access check receives the exact operation and typed channel.
pub type AccessCheck(payload) {
  /// Resolve the reader's current authority to open this feed.
  OpenFeed(feed: FeedId)
  /// Check the actual origin, current audience, metadata and sources.
  DeliverEntry(entry: Entry(payload))
}

/// A subject and access check bound to one reader and feed. The principal
/// identifies the reader. Reload current grants on each delivery.
pub opaque type Subscription(payload) {
  /// Retain the check itself so that opening a feed cannot grant future reads.
  Subscription(
    feed: FeedId,
    reader: Principal,
    owner: Pid,
    subject: Subject(Entry(payload)),
    authorize: fn(Principal, AccessCheck(payload)) ->
      Result(Nil, Error(AgentError)),
  )
}

/// Scoped payload identity retained separately from private content.
pub type ContentRef {
  /// Pair this identity with the durable event, run and feed position.
  ContentRef(organization: String, reference: Uuid)
}

/// Trusted projection of a single authorized event under a current reader.
pub type ContentRow(value) {
  /// Removed requires a confirmed removal marker, never just missing bytes.
  ContentRow(reader: String, entry: Entry(ContentRef), content: Content(value))
}

/// Read an event and its sources under current authorization in one query.
pub type ContentStore(connection, value) {
  /// Return HistoryDenied before disclosing existence to an unauthorized reader.
  /// Reserve None for an authorized lookup with no matching event.
  ContentStore(
    connection: connection,
    read: fn(connection, Principal, Entry(ContentRef)) ->
      Result(Option(ContentRow(value)), Error(AgentError)),
  )
}

/// Preserve the original placement even when the body has been removed.
/// Validate public text separately before delivering it to a live subscriber.
///
/// ### Read a private event body under current authority <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/event_content.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/event.{
///   type ContentRef, type ContentStore, type Entry, load_content,
/// }
/// import dream_agent/replay.{type Content}
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn read_content(
///   entry: Entry(ContentRef),
///   store: ContentStore(connection, value),
///   reader: Principal,
/// ) -> Result(Option(Entry(Content(value))), Error(AgentError)) {
///   load_content(entry, store, by: reader)
/// }
/// ```
pub fn load_content(
  entry: Entry(ContentRef),
  store: ContentStore(connection, value),
  by person: Principal,
) -> Result(Option(Entry(Content(value))), Error(AgentError)) {
  case entry.payload.organization == person.organization {
    False -> Error(create_content_denial())
    True -> load_bound_content(entry, store, person)
  }
}

/// Check the complete display value before live delivery or replay.
/// Call this after rendering and before making a public entry. The reader
/// must also have current access to the content and all its sources.
///
/// ### Release a checked reply or a safe disposition <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/display_reply.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent}
/// import dream_agent/error.{type AgentError, handle_tripwire}
/// import dream_agent/event.{type Update, RunFinished, create_checked_text}
/// import dream_agent/outcome.{outcome_to_summary}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn display_reply(
///   agent: Agent(services, input, output),
///   text: String,
/// ) -> Result(Update, Error(AgentError)) {
///   case create_checked_text(agent, text) {
///     Ok(update) -> Ok(update)
///     Error(problem) -> {
///       use outcome <- try(handle_tripwire(problem))
///       Ok(RunFinished(outcome_to_summary(outcome)))
///     }
///   }
/// }
/// ```
pub fn create_checked_text(
  agent: Agent(services, input, output),
  text: String,
) -> Result(Update, Error(AgentError)) {
  use Nil <- try(validate_content(agent, OutputText(text)))
  Ok(CheckedText(ReleasedText(text)))
}

/// Read the checked display value. Keep it within its authorized audience.
///
/// ### Read checked text from a public update <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/read_display.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/event.{type Update, CheckedText, get_text}
/// import gleam/option.{type Option, None, Some}
///
/// pub fn read_display(update: Update) -> Option(String) {
///   case update {
///     CheckedText(value) -> Some(get_text(value))
///     _ -> None
///   }
/// }
/// ```
pub fn get_text(text: ReleasedText) -> String {
  text.value
}

/// Open a public channel for one authenticated reader. The trusted check
/// must reject unreleased content and unauthorized metadata.
///
/// ### Open a public update channel <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/public_updates.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/event.{
///   type AccessCheck, type Entry, type FeedId, type Subscription, type Update,
///   start_updates,
/// }
/// import dream_errors.{type Error}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn public_updates(
///   feed: FeedId,
///   authorize: fn(Principal, AccessCheck(Update)) ->
///     Result(Nil, Error(AgentError)),
///   by reader: Principal,
///   to subject: Subject(Entry(Update)),
/// ) -> Result(Subscription(Update), Error(AgentError)) {
///   start_updates(feed, authorize, by: reader, to: subject)
/// }
/// ```
pub fn start_updates(
  feed: FeedId,
  authorize: fn(Principal, AccessCheck(Update)) ->
    Result(Nil, Error(AgentError)),
  by reader: Principal,
  to subject: Subject(Entry(Update)),
) -> Result(Subscription(Update), Error(AgentError)) {
  start_subscription(feed, authorize, reader, subject)
}

/// Open a separate developer channel. Require diagnostic permission even
/// when the reader already has permission to receive public updates.
///
/// ### Open a separately authorized developer channel <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/developer_diagnostics.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/event.{
///   type AccessCheck, type Diagnostic, type Entry, type FeedId, type Subscription,
///   start_diagnostics,
/// }
/// import dream_errors.{type Error}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn developer_diagnostics(
///   feed: FeedId,
///   authorize: fn(Principal, AccessCheck(Diagnostic)) ->
///     Result(Nil, Error(AgentError)),
///   by reader: Principal,
///   to subject: Subject(Entry(Diagnostic)),
/// ) -> Result(Subscription(Diagnostic), Error(AgentError)) {
///   start_diagnostics(feed, authorize, by: reader, to: subject)
/// }
/// ```
pub fn start_diagnostics(
  feed: FeedId,
  authorize: fn(Principal, AccessCheck(Diagnostic)) ->
    Result(Nil, Error(AgentError)),
  by reader: Principal,
  to subject: Subject(Entry(Diagnostic)),
) -> Result(Subscription(Diagnostic), Error(AgentError)) {
  start_subscription(feed, authorize, reader, subject)
}

/// Check the feed and current authority before each send. Supply committed
/// entries in feed order. Success reports a send, never an acknowledgement
/// or a persisted resume position.
///
/// ### Deliver a committed entry <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/route_event.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/event.{type Entry, type Subscription, route_entry}
/// import dream_errors.{type Error}
///
/// pub fn route_event(
///   subscription: Subscription(payload),
///   entry: Entry(payload),
/// ) -> Result(Nil, Error(AgentError)) {
///   route_entry(subscription, entry)
/// }
/// ```
pub fn route_entry(
  subscription: Subscription(payload),
  entry: Entry(payload),
) -> Result(Nil, Error(AgentError)) {
  use Nil <- try(validate_feed(subscription.feed, entry))
  use Nil <- try(subscription.authorize(
    subscription.reader,
    DeliverEntry(entry),
  ))
  route_subject(subscription, entry)
}

fn start_subscription(
  feed: FeedId,
  authorize: fn(Principal, AccessCheck(payload)) ->
    Result(Nil, Error(AgentError)),
  reader: Principal,
  subject: Subject(Entry(payload)),
) -> Result(Subscription(payload), Error(AgentError)) {
  use Nil <- try(authorize(reader, OpenFeed(feed)))
  use owner <- try(require_owner(subject))
  Ok(Subscription(feed, reader, owner, subject, authorize))
}

fn validate_feed(
  feed: FeedId,
  entry: Entry(payload),
) -> Result(Nil, Error(AgentError)) {
  case entry.cursor.feed == feed {
    True -> Ok(Nil)
    False ->
      Error(
        agent_error_to_dream_error(AgentError(
          Some(entry.run_id),
          None,
          FeedMismatch,
        )),
      )
  }
}

fn require_owner(subject: Subject(message)) -> Result(Pid, Error(AgentError)) {
  case subject_owner(subject) {
    Ok(pid) -> Ok(pid)
    Error(Nil) -> Error(create_unavailable())
  }
}

fn route_subject(
  subscription: Subscription(payload),
  entry: Entry(payload),
) -> Result(Nil, Error(AgentError)) {
  case subject_name(subscription.subject) {
    Error(Nil) -> Ok(send(subscription.subject, entry))
    Ok(name) -> route_named(subscription, entry, name)
  }
}

fn route_named(
  subscription: Subscription(payload),
  entry: Entry(payload),
  name: Name(Entry(payload)),
) -> Result(Nil, Error(AgentError)) {
  use current <- try(require_owner(subscription.subject))
  case current == subscription.owner {
    True -> {
      let _sent = route_bound(current, #(name, entry))
      Ok(Nil)
    }
    False -> Error(create_unavailable())
  }
}

fn load_bound_content(
  entry: Entry(ContentRef),
  store: ContentStore(connection, value),
  person: Principal,
) -> Result(Option(Entry(Content(value))), Error(AgentError)) {
  use row <- try(store.read(store.connection, person, entry))
  case row {
    None -> Ok(None)
    Some(found) -> validate_content_row(entry, found, person)
  }
}

fn validate_content_row(
  entry: Entry(ContentRef),
  row: ContentRow(value),
  person: Principal,
) -> Result(Option(Entry(Content(value))), Error(AgentError)) {
  case #(row.entry, row.reader) == #(entry, person.id) {
    False -> Error(create_content_denial())
    True -> Ok(Some(Entry(..entry, payload: row.content)))
  }
}

fn create_content_denial() -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(
    None,
    None,
    HistoryDenied("Content access denied"),
  ))
}

fn create_unavailable() -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, SubscriberUnavailable))
}

// Named subjects receive the pair of name and message. Use the resolved
// PID for this send. Looking up a name again could reach a new reader.
@external(erlang, "erlang", "send")
fn route_bound(
  owner: Pid,
  message: #(Name(value), value),
) -> #(Name(value), value)
