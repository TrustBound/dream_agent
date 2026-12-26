//// Typed inputs to managed execution. Constructing a command grants no
//// authority. The runtime must resolve the current binding and check the principal before dispatch.

import dream_access.{
  type Actor, type AgentRef, type AuditRecord, type Principal, type Rules,
  type Verdict, Action, Actor, Allow, AsItself, AuditRecord, Deny, InvalidScope,
}
import dream_agent/access.{type Operation, CancelRun, ResumeRun, Start}
import dream_agent/action.{type ActionRef}
import dream_agent/agent.{type AgentBinding, get_agent_ref}
import dream_agent/authorization.{
  type ManagedAuthority, type ManagedResult, type ManagedStore, AccessDenied,
  Applied, Current, Inactive, ManagedStore, ReviewRequired, run_authorized,
}
import dream_agent/config.{
  type Controls, type Definition, type Pin, type Registry, type StoredInput,
  StoredOutput, create_controls, deserialize_input, deserialize_output,
  find_active_pin, find_sponsor_loader, find_tools, require_controls,
  require_definition, serialize_delivery,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{InvalidPublicationWindow}
import dream_agent/goal.{type Assessment, type GoalRef}
import dream_agent/identity.{
  type DefinitionVersion, type RunId, type RunVersion, type SessionId,
}
import dream_agent/internal/agent/authority.{type SponsorLoader}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/limit.{
  type Budget, type InheritedBudget, type Limits, type ResolvedControls,
}
import dream_agent/message.{type ResultPart, type UserPart}
import dream_agent/outcome.{
  type Driver, type Output, type Reason, type RunStatus, type StepKind,
  Automatic, Cancelled, Completed, ConfigInvalid, DefinitionUnavailable,
  EditDoesNotFit, Finished, HistoryDenied, JsonOutput, Manual, ModelCallStep,
  OutputPending, Ready, RuleScopeMismatch, RunChanged, RunFinished, RunNotFound,
  Running, StartRefused, StartReviewRequired, TextOutput, ToolBindingMismatch,
  ToolCallStep, UserMessageStep, Waiting, WorkflowStep,
}
import dream_agent/provider.{type ToolDefinition}
import dream_agent/schedule.{type Tick}
import dream_agent/tool.{type Tool, get_definition}
import dream_agent/topic.{
  type MessageId, type Publication, type Topic, Completion, Named, build_message,
  get_source, serialize_publication,
}
import dream_errors.{type Error}
import dream_uuid.{type Uuid}
import gleam/json.{type Json, string, to_string}
import gleam/list.{all, any, append, contains, map, reverse, try_map}
import gleam/option.{type Option, None, Some, unwrap}
import gleam/result.{try}
import gleam/time/duration.{type Duration, to_seconds_and_nanoseconds}

/// A request to start an agent with the authenticated principal of the harness.
/// A pure agent definition has no organization or caller.
pub type StartCommand(services, input, output) {
  /// The input must match the agent. Supply current membership in by.
  StartCommand(
    agent: AgentBinding(services, input, output),
    input: input,
    by: Principal,
  )
}

/// The caller chooses how long to observe an automatic run.
pub type ReturnWhen {
  /// Return the first pause or terminal state.
  OnPauseOrFinish
  /// Wait through pauses until a terminal execution state.
  OnFinish
}

/// Accepted input order belongs to the session, including during handoffs.
pub type SessionOrder {
  /// All input sources share the session sequence.
  SharedOrder
  /// Each source has its own sequence.
  PerSourceOrder
}

/// A fresh session has an effective order. An existing one keeps its own.
pub type SessionTarget {
  /// Persist the effective choice during acceptance.
  NewSession(order: SessionOrder)
  /// If supplied, check the expectation against the stored order.
  ExistingSession(id: SessionId, expected: Option(SessionOrder))
  /// Compare the active agent and order again under the acceptance lock.
  ActiveSession(id: SessionId, order: SessionOrder)
}

/// A typed agent without the required input.
pub opaque type RequestDraft(services, input, output) {
  /// The definition determines the only input type accepted here.
  RequestDraft(agent: AgentBinding(services, input, output))
  /// Resolve a fresh text input only after checking for prior acceptance.
  SessionDraft(session: SessionId)
}

/// A ready request, independent of how the caller intends to drive it.
pub opaque type RunRequest(services, input, output) {
  /// Preserve the action and attachment order supplied by the caller.
  RunRequest(
    input: InputSelection(services, input, output),
    controls: Controls,
    source: Option(InputSource),
    order: Option(SessionOrder),
    goal: Option(GoalRef),
    actions: List(#(ActionRef, Tool(services))),
    parts: List(UserPart),
    metadata: Option(Json),
    readers: List(ReaderId),
  )
}

/// Keep the stable intent with its declared tool. This grants no permission.
pub type ActionBinding {
  /// The store verifies the registration under the pinned definition.
  ActionBinding(action: ActionRef, tool: ToolDefinition)
}

/// An identity without a role snapshot. Resolve current membership on use.
pub type ReaderId {
  /// Person identifiers are local to an organization.
  ReaderId(organization: String, id: String)
}

/// The run's original accountable member and additional recipients.
/// A reader has no inherent execution, review or journal rights.
pub type RunAudience {
  /// Keep additional readers distinct from the starter, even after a handoff.
  RunAudience(starter: ReaderId, readers: List(ReaderId))
}

/// A committed snapshot for advancing or observing a run. Keep the
/// assessment as of this version even when a shared goal changes later.
/// Without an evaluation, use NotAssessed independently of execution status.
pub type Run {
  /// A version identifies a committed transition, not a lease or action.
  Run(
    id: RunId,
    version: RunVersion,
    driver: Driver,
    session_id: SessionId,
    order: SessionOrder,
    pin: Pin,
    organization: String,
    status: RunStatus,
    goal: Option(GoalRef),
    assessment: Assessment,
    actions: List(ActionBinding),
    audience: RunAudience,
  )
}

/// A trusted delivery identity. Equal bodies can have different identities.
pub type InputSource {
  /// Keep the source namespace separate from the identifier it assigned.
  InputSource(source: String, id: String)
}

/// A delivery belongs to a session even when the active agent changes.
pub type InputKey {
  /// Resolve the organization from the authenticated caller.
  InputKey(organization: String, session: SessionId, source: InputSource)
}

/// A store must recheck access to this receipt on every redelivery.
pub type Acceptance {
  /// The original snapshot links the input to its run and later transitions.
  Acceptance(key: InputKey, person: String, initial: Run)
}

/// An authorized input in the selected session or fork. Read its effective
/// content and exact registered codec after checking the original sources.
pub type RecordedInput(input, output) {
  /// For a fork, key identifies the input in the fork's view.
  RecordedInput(
    key: InputKey,
    order: SessionOrder,
    value: StoredInput,
    definition: Definition(input, output),
  )
}

/// A scoped active binding supplied by an authorized session adapter.
pub type Speaker(services, input, output) {
  /// Return the caller, exact session and persisted order with the agent.
  Speaker(
    by: Principal,
    session: SessionId,
    order: SessionOrder,
    agent: AgentBinding(services, input, output),
    definition: Definition(input, output),
  )
}

type InputSelection(services, input, output) {
  Supplied(
    agent: AgentBinding(services, input, output),
    value: input,
    target: Option(SessionId),
  )
  Continued(agent: AgentBinding(services, input, output), session: SessionId)
  ActiveInput(session: SessionId, value: input)
}

type SelectedInput(services, input, output) {
  SelectedInput(
    agent: AgentBinding(services, input, output),
    value: input,
    pin: Pin,
    target: SessionTarget,
    previous: Option(InputSource),
  )
}

/// Acceptance data for a typed writer. Resolve authority and the original
/// agent's codec from trusted registrations before storing any input.
pub type Submission(services, input, output) {
  /// A manual driver creates ready work. An automatic driver schedules it.
  Submission(
    command: StartCommand(services, input, output),
    version: DefinitionVersion,
    driver: Driver,
    target: SessionTarget,
    controls: ResolvedControls(Uuid),
    goal: Option(GoalRef),
    actions: List(ActionBinding),
    parts: List(UserPart),
    metadata: Option(Json),
    source: Option(InputSource),
    previous: Option(InputSource),
    readers: List(ReaderId),
  )
}

/// Identify the authenticated trigger independently of the acting agent.
pub type StartSource {
  /// Only the submitter's organization supplies scope.
  SubmittedBy(person: Principal)
  /// The trusted clock supplies the original occurrence.
  ScheduledBy(tick: Tick)
}

/// The current start gate for one organization and stable agent reference.
pub type SponsorStatus {
  /// Evaluate the current start rules and sponsor membership.
  StartsEnabled
  /// A sponsor has stopped new independent starts.
  StartsSuspended
}

/// A requested change to independent starts. This cannot grant a Start rule.
pub type SponsorChange {
  /// Block submitted and scheduled starts.
  SuspendAgent
  /// Remove the suspension and keep all current permission checks.
  RestoreAgent
}

/// The protected state supplied by the harness under the same lock as starts.
pub type SponsorScope(services) {
  /// The current authenticated principal and transaction-bound services.
  SponsorScope(person: Principal, services: services)
}

/// A private audit fact for the requested change.
pub type SponsorRecord {
  /// Include the active definition and the current person, even on refusal.
  SponsorRecord(
    pin: Pin,
    by: Principal,
    change: SponsorChange,
    verdict: Verdict,
  )
}

/// An adapter for one transaction. Bind the active registration, current
/// membership, audit and gate to the same organization and agent lock.
pub type SponsorChangeWriter(transaction, services) {
  /// Authenticate the caller in load. Apply only an allowed change, returning
  /// the stored gate. Roll back both writes on any error.
  SponsorChangeWriter(
    transaction: transaction,
    registry: Registry(services),
    load: fn(transaction, Pin, Principal) ->
      Result(SponsorScope(services), Error(AgentError)),
    record: fn(transaction, SponsorRecord) -> Result(Nil, Error(AgentError)),
    apply: fn(transaction, SponsorRecord) ->
      Result(SponsorStatus, Error(AgentError)),
  )
}

/// Current facts from the protected start transaction.
pub type StartScope(services) {
  /// Authenticate the submitter or recheck the exact due occurrence under
  /// lock. Reject a revoked source and supply the current suspension state.
  StartScope(
    source: StartSource,
    services: services,
    rules: Rules(Operation),
    status: SponsorStatus,
  )
}

/// The adapter must retain its locks until the decision and any new work
/// commit together. Keep audit evidence private to the authorized audience.
pub type SponsorWriter(store, services, payload, value) {
  /// Resolve fresh scope, record the checked actor and accept only on allow.
  SponsorWriter(
    load: fn(store, Pin, StartSource) ->
      Result(StartScope(services), Error(AgentError)),
    record: fn(store, Pin, StartSource, AuditRecord(Operation)) ->
      Result(Nil, Error(AgentError)),
    accept: fn(store, Pin, StartSource, payload, AuditRecord(Operation)) ->
      Result(value, Error(AgentError)),
  )
}

type StartAttempt(store, services, payload, value) {
  StartAttempt(
    store: store,
    writer: SponsorWriter(store, services, payload, value),
    pin: Pin,
    source: StartSource,
    payload: payload,
  )
}

/// The transactional adapter for a managed harness. Callback arguments
/// always include the authenticated caller, directly or in the submission.
pub type RunStore(store, services, input, output) {
  /// Accept must atomically register the run, effective session order and
  /// input. Read checks current access. Advance checks the committed snapshot
  /// under lock with current ownership before doing one unit of work.
  /// Await observes durable transitions from acceptance, even across hosts.
  /// Recording checks the current audience before it returns stored input.
  /// Receipt checks current access before revealing a prior acceptance.
  /// Sponsored starts require their own writer. Their submitted principal
  /// identifies the source, never the authority to use for execution.
  /// Speaker resolves a currently authorized text binding on fresh inputs.
  /// For ActiveSession, accept must verify the active reference, pin, caller
  /// and stored order again under lock before creating work.
  /// Under lock, accept must repeat those checks, compare the original
  /// source, pin, value and order, and resolve concurrent redelivery once.
  RunStore(
    store: store,
    registry: Registry(services),
    sponsored: Option(
      SponsorWriter(store, services, Submission(services, input, output), Run),
    ),
    speaker: Option(
      fn(store, SessionId, Principal) ->
        Result(Speaker(services, input, output), Error(AgentError)),
    ),
    recording: fn(store, SessionId, Principal) ->
      Result(RecordedInput(input, output), Error(AgentError)),
    receipt: fn(store, InputKey, Principal) ->
      Result(Option(Acceptance), Error(AgentError)),
    inherited: fn(store, Principal, Pin) ->
      Result(List(InheritedBudget(Uuid)), Error(AgentError)),
    accept: fn(store, Submission(services, input, output)) ->
      Result(Run, Error(AgentError)),
    read: fn(store, RunId, Principal) -> Result(Option(Run), Error(AgentError)),
    advance: fn(store, Run, Principal) -> Result(Run, Error(AgentError)),
    await: fn(store, Run, ReturnWhen, Principal) ->
      Result(Run, Error(AgentError)),
  )
}

/// An explicit change requested for one version of a run.
pub type RunControl {
  /// Keep the reason in removable, access-controlled content.
  Cancel(reason: String)
  /// Rebuild the authorized transcript before returning to ready.
  Resume
}

/// Current facts read under lock after the operation was allowed.
pub type ControlScope {
  /// Resolve the submitter from the authenticated actor for the audit record.
  ControlScope(current: Run, submitter: String)
}

/// A trusted adapter for one transaction. The protected authority callback
/// locks and reads the exact run under current access. Record every verdict.
pub type ControlStore(transaction, caller) {
  /// Save checks the live lease, generation, authority, version and exact
  /// details. Cancel live descendants first and close pending decisions.
  /// Resume requires a checked transcript and capacity. Return the fresh
  /// version from the same write. Roll back on error and publish only
  /// after commit. An uncertain commit needs a new authorized read.
  ControlStore(
    authority: ManagedStore(transaction, caller, ControlScope),
    save: fn(transaction, ControlScope, RunControl) ->
      Result(RunVersion, Error(AgentError)),
  )
}

/// A harness-owned transaction boundary and local worker signal.
/// Keep the worker registry private and scoped to the owning runtime.
pub type ControlDriver(transaction, caller) {
  /// Execute the supplied function once under current authority.
  /// Commit successful results, including review and denial records.
  /// Return the function's own result only after commit. Roll back
  /// errors. Report any uncertain commit as an error for reconciliation.
  /// Signal only workers bound to the supplied organization, run and
  /// old version. A signal must tolerate absent or already exited workers.
  ControlDriver(
    transact: fn(
      fn(ControlStore(transaction, caller)) ->
        Result(ManagedResult(Run), Error(AgentError)),
    ) -> Result(ManagedResult(Run), Error(AgentError)),
    interrupt: fn(String, RunId, RunVersion) -> Nil,
  )
}

/// A new branch can change a displayed value but never an effect or approval.
pub type StepEdit {
  /// Replace the user input at the cut.
  UserMessageEdit(parts: List(UserPart))
  /// Keep the call, its outcome and all recorded effect evidence.
  ToolResultEdit(parts: List(ResultPart))
  /// Supply a new value for a stage or workflow output.
  StageOutputEdit(output: Output)
  /// Replace the whole response. Its old reasoning and signatures cannot follow it.
  AssistantTextEdit(text: String)
}

/// A source session and an inclusive position in its authorized history.
pub opaque type ForkRequest {
  /// The authenticated editor is supplied separately at execution time.
  ForkRequest(session: SessionId, sequence: Int, edit: Option(StepEdit))
}

/// The store reads the actual recorded kind at the original position.
pub type ForkPoint {
  /// An inherited start cannot acquire a later completion.
  StartedStep(kind: StepKind)
  /// A completed step can accept an edit of the corresponding kind.
  FinishedStep(kind: StepKind)
}

/// The complete operation passed to the transactional writer.
pub type ForkWrite {
  /// Derive organization and editor identity from the same principal.
  ForkWrite(
    session: SessionId,
    sequence: Int,
    by: Principal,
    edit: Option(StepEdit),
  )
}

/// Supply a trusted store with a scoped read and an atomic write. At write
/// time recheck authority, content availability and the pinned definition.
pub type ForkStore(store) {
  /// The writer must commit the new session, edit body, links and audit together.
  ForkStore(
    store: store,
    read: fn(store, SessionId, Int, Principal) ->
      Result(ForkPoint, Error(AgentError)),
    save: fn(store, ForkWrite) -> Result(SessionId, Error(AgentError)),
  )
}

/// Choose which occurrence anchors the duplicate window.
pub type WindowMode {
  /// Reuse the original acceptance instant.
  FixedWindow
  /// Move the anchor to the latest duplicate of the same message.
  SlidingWindow
}

/// A trusted publisher bound to a specific submission and application.
pub type PublicationWriter(connection) {
  /// Keep the proposed ID stable across uncertain outcomes. In save, verify
  /// tenant, actor and topic authority, and return the committed ID only.
  PublicationWriter(
    connection: connection,
    proposed: MessageId,
    save: fn(connection, Principal, Publication, WindowMode, Int) ->
      Result(MessageId, Error(AgentError)),
  )
}

/// A checked window for one publication. The stored unit is nanoseconds.
pub opaque type Publisher(connection) {
  Publisher(
    writer: PublicationWriter(connection),
    mode: WindowMode,
    nanoseconds: Int,
  )
}

/// Require the caller to supply both the policy and the duration.
///
/// ### Publish with a fixed or sliding window <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/windowed_message.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{
///   type PublicationWriter, type WindowMode, create_publisher, save_publication,
/// }
/// import dream_agent/topic.{type MessageId, type Topic}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
/// import gleam/time/duration.{type Duration}
///
/// pub fn submit_event(
///   value: value,
///   channel: Topic(value),
///   writer: PublicationWriter(connection),
///   actor: Principal,
///   policy: WindowMode,
///   window: Duration,
/// ) -> Result(MessageId, Error(AgentError)) {
///   use publisher <- try(create_publisher(writer, mode: policy, duration: window))
///   save_publication(value, publisher, by: actor, to: channel)
/// }
/// ```
pub fn create_publisher(
  writer: PublicationWriter(connection),
  mode mode: WindowMode,
  duration duration: Duration,
) -> Result(Publisher(connection), Error(AgentError)) {
  let #(seconds, nanos) = to_seconds_and_nanoseconds(duration)
  let total = seconds * 1_000_000_000 + nanos
  case total > 0 {
    True -> Ok(Publisher(writer, mode, total))
    False ->
      Error(
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ConfigInvalid(InvalidPublicationWindow(duration)),
        )),
      )
  }
}

/// Commit a named topic event and its deliveries or reuse the existing ID.
/// Completion topics originate from their managed producer.
///
/// ### Publish with a fixed or sliding window <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/windowed_message.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{
///   type PublicationWriter, type WindowMode, create_publisher, save_publication,
/// }
/// import dream_agent/topic.{type MessageId, type Topic}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
/// import gleam/time/duration.{type Duration}
///
/// pub fn submit_event(
///   value: value,
///   channel: Topic(value),
///   writer: PublicationWriter(connection),
///   actor: Principal,
///   policy: WindowMode,
///   window: Duration,
/// ) -> Result(MessageId, Error(AgentError)) {
///   use publisher <- try(create_publisher(writer, mode: policy, duration: window))
///   save_publication(value, publisher, by: actor, to: channel)
/// }
/// ```
pub fn save_publication(
  value: value,
  publisher: Publisher(connection),
  by actor: Principal,
  to channel: Topic(value),
) -> Result(MessageId, Error(AgentError)) {
  let writer = publisher.writer
  case get_source(channel) {
    Completion(_) ->
      Error(
        agent_error_to_dream_error(AgentError(None, None, DefinitionUnavailable)),
      )
    Named(codec) -> {
      let message = build_message(channel, value, id: writer.proposed)
      let publication = serialize_publication(message, using: codec)
      writer.save(
        writer.connection,
        actor,
        publication,
        publisher.mode,
        publisher.nanoseconds,
      )
    }
  }
}

/// Recheck the active registration and current sponsors before changing
/// independent starts. Supply a transaction-bound writer. Never treat a
/// restoration as permission to start an agent.
///
/// ### Change the gate for independent starts <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/sponsor_change.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef, type Principal}
/// import dream_agent/authorization.{type ManagedResult}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{
///   type SponsorChange, type SponsorChangeWriter, type SponsorStatus,
///   save_sponsor_change,
/// }
/// import dream_errors.{type Error}
///
/// pub fn change_starts(
///   agent: AgentRef,
///   writer: SponsorChangeWriter(transaction, services),
///   person: Principal,
///   change: SponsorChange,
/// ) -> Result(ManagedResult(SponsorStatus), Error(AgentError)) {
///   save_sponsor_change(agent, writer, by: person, change:)
/// }
/// ```
pub fn save_sponsor_change(
  agent: AgentRef,
  writer: SponsorChangeWriter(transaction, services),
  by caller: Principal,
  change change: SponsorChange,
) -> Result(ManagedResult(SponsorStatus), Error(AgentError)) {
  use pin <- try(find_active_pin(agent, writer.registry))
  use scope <- try(writer.load(writer.transaction, pin, caller))
  use Nil <- try(validate_start_source(
    SubmittedBy(caller),
    SubmittedBy(scope.person),
  ))
  use sponsors <- try(find_sponsor_loader(pin, writer.registry))
  let request =
    SponsorRecord(
      pin,
      scope.person,
      change,
      Deny("A current sponsor is required."),
    )
  case sponsors {
    None -> save_sponsor_refusal(writer, request)
    Some(loader) ->
      authorize_sponsor_change(writer, request, scope.services, loader)
  }
}

/// In the clock commit callback, authorize an active subscriber with the
/// original publication and tick. The writer checks the due occurrence,
/// audience and source together. A denied schedule starts no run.
///
/// ### Start an authorized scheduled subscriber <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/scheduled_start.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/authorization.{type ManagedResult}
/// import dream_agent/config.{type Pin, type Registry, type StoredInput}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{type SponsorWriter, start_scheduled_agent}
/// import dream_agent/schedule.{type Tick}
/// import dream_agent/topic.{type Publication}
/// import dream_errors.{type Error}
///
/// pub fn start_subscriber(
///   tick: Tick,
///   message: Publication,
///   pin: Pin,
///   registry: Registry(services),
///   transaction: store,
///   writer: SponsorWriter(store, services, StoredInput, value),
/// ) -> Result(ManagedResult(value), Error(AgentError)) {
///   start_scheduled_agent(
///     tick,
///     message,
///     to: pin,
///     using: registry,
///     transaction: transaction,
///     writer: writer,
///   )
/// }
/// ```
pub fn start_scheduled_agent(
  tick: Tick,
  publication: Publication,
  to pin: Pin,
  using registry: Registry(services),
  transaction store: store,
  writer writer: SponsorWriter(store, services, StoredInput, value),
) -> Result(ManagedResult(value), Error(AgentError)) {
  use Nil <- try(require_tick_message(tick, publication))
  use payload <- try(serialize_delivery(publication, to: pin, using: registry))
  use loader <- try(find_sponsor_loader(pin, registry))
  let attempt = StartAttempt(store, writer, pin, ScheduledBy(tick), payload)
  case loader {
    None -> save_missing_sponsorship(attempt)
    Some(sponsors) -> run_sponsored_start(attempt, sponsors)
  }
}

/// Begin with the binding for this input and output type.
///
/// ### Supply the required input and run settings <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/ready_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/execution.{
///   type RunRequest, create_request, set_budget, set_input, set_limits,
/// }
/// import dream_agent/limit.{type Budget, type Limits}
///
/// pub fn ready_request(
///   binding: AgentBinding(services, input, output),
///   input: input,
///   limits: Limits,
///   budget: Budget,
/// ) -> RunRequest(services, input, output) {
///   create_request(agent: binding)
///   |> set_input(input)
///   |> set_limits(limits)
///   |> set_budget(budget)
/// }
/// ```
pub fn create_request(
  agent agent: AgentBinding(services, input, output),
) -> RequestDraft(services, input, output) {
  RequestDraft(agent)
}

/// Follow the active text agent at submission. A recognized redelivery
/// retains the original run even if the session has since changed agents.
///
/// ### Send new text to the active session agent <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/session_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/execution.{type RunRequest, create_session_request, set_input}
/// import dream_agent/identity.{type SessionId}
///
/// pub fn session_input(
///   session: SessionId,
///   text: String,
/// ) -> RunRequest(services, String, String) {
///   create_session_request(session:) |> set_input(text)
/// }
/// ```
pub fn create_session_request(
  session session: SessionId,
) -> RequestDraft(services, String, String) {
  SessionDraft(session)
}

/// Supply the required input, including plain text for a text agent.
///
/// ### Supply the required input and run settings <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/ready_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/execution.{
///   type RunRequest, create_request, set_budget, set_input, set_limits,
/// }
/// import dream_agent/limit.{type Budget, type Limits}
///
/// pub fn ready_request(
///   binding: AgentBinding(services, input, output),
///   input: input,
///   limits: Limits,
///   budget: Budget,
/// ) -> RunRequest(services, input, output) {
///   create_request(agent: binding)
///   |> set_input(input)
///   |> set_limits(limits)
///   |> set_budget(budget)
/// }
/// ```
pub fn set_input(
  draft: RequestDraft(services, input, output),
  value: input,
) -> RunRequest(services, input, output) {
  case draft {
    RequestDraft(agent) -> build_request(Supplied(agent, value, None))
    SessionDraft(session) -> build_request(ActiveInput(session, value))
  }
}

/// Identify the people who will receive shared output. Keep the authenticated
/// starter separately. The store must resolve current permissions for everyone.
/// This setting conveys no permission to act or review.
///
/// ### Name the recipients of a shared run <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/answer_in_channel.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{
///   type Run, type RunStore, create_request, run_agent, set_input, set_readers,
/// }
/// import dream_errors.{type Error}
///
/// pub fn answer_in_channel(
///   agent: AgentBinding(services, String, output),
///   question: String,
///   channel_members: List(Principal),
///   commands: RunStore(store, services, String, output),
///   by member: Principal,
/// ) -> Result(Run, Error(AgentError)) {
///   create_request(agent:)
///   |> set_input(question)
///   |> set_readers(channel_members)
///   |> run_agent(commands, by: member)
/// }
/// ```
pub fn set_readers(
  request: RunRequest(services, input, output),
  readers: List(Principal),
) -> RunRequest(services, input, output) {
  RunRequest(..request, readers: map(readers, get_identity))
}

/// Use the authorized stored input at the selected session or fork.
/// The caller supplies a typed binding. The original version must still be registered.
///
///
/// ### Continue from a recorded input with a distinct delivery identity <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/continued_session.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/execution.{
///   type InputSource, type RunRequest, create_continuation, set_source,
/// }
/// import dream_agent/identity.{type SessionId}
///
/// pub fn continued_session(
///   session: SessionId,
///   agent agent: AgentBinding(services, input, output),
///   source source: InputSource,
/// ) -> RunRequest(services, input, output) {
///   create_continuation(session, agent:)
///   |> set_source(source)
/// }
/// ```
pub fn create_continuation(
  session: SessionId,
  agent agent: AgentBinding(services, input, output),
) -> RunRequest(services, input, output) {
  build_request(Continued(agent, session))
}

/// Identify this delivery separately from the input it may continue.
/// Reuse the identity for redelivery in the same session. Allocate a new
/// one for an intentional repeat. The adapter attributes unkeyed input.
///
///
/// ### Continue from a recorded input with a distinct delivery identity <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/continued_session.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/execution.{
///   type InputSource, type RunRequest, create_continuation, set_source,
/// }
/// import dream_agent/identity.{type SessionId}
///
/// pub fn continued_session(
///   session: SessionId,
///   agent agent: AgentBinding(services, input, output),
///   source source: InputSource,
/// ) -> RunRequest(services, input, output) {
///   create_continuation(session, agent:)
///   |> set_source(source)
/// }
/// ```
pub fn set_source(
  request: RunRequest(services, input, output),
  source: InputSource,
) -> RunRequest(services, input, output) {
  RunRequest(..request, source: Some(source))
}

/// Select an existing session without resetting its accepted input order.
///
/// ### Bind a goal and an intended action to an existing session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bound_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/action.{type ActionRef}
/// import dream_agent/execution.{
///   type RunRequest, type SessionOrder, add_action, add_parts, set_goal,
///   set_metadata, set_session, set_session_order,
/// }
/// import dream_agent/goal.{type GoalRef}
/// import dream_agent/identity.{type SessionId}
/// import dream_agent/message.{type UserPart}
/// import dream_agent/tool.{type Tool}
/// import gleam/json.{type Json}
///
/// pub fn bound_request(
///   request: RunRequest(services, input, output),
///   session: SessionId,
///   order: SessionOrder,
///   goal: GoalRef,
///   action: ActionRef,
///   tool: Tool(services),
///   parts: List(UserPart),
///   metadata: Json,
/// ) -> RunRequest(services, input, output) {
///   request
///   |> set_session(session)
///   |> set_session_order(order)
///   |> set_goal(goal)
///   |> add_action(action, tool:)
///   |> add_parts(parts)
///   |> set_metadata(metadata)
/// }
/// ```
pub fn set_session(
  request: RunRequest(services, input, output),
  session: SessionId,
) -> RunRequest(services, input, output) {
  let selection = set_target(request.input, session)
  RunRequest(..request, input: selection)
}

/// Set the order for a new session or require the same stored order.
///
/// ### Bind a goal and an intended action to an existing session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bound_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/action.{type ActionRef}
/// import dream_agent/execution.{
///   type RunRequest, type SessionOrder, add_action, add_parts, set_goal,
///   set_metadata, set_session, set_session_order,
/// }
/// import dream_agent/goal.{type GoalRef}
/// import dream_agent/identity.{type SessionId}
/// import dream_agent/message.{type UserPart}
/// import dream_agent/tool.{type Tool}
/// import gleam/json.{type Json}
///
/// pub fn bound_request(
///   request: RunRequest(services, input, output),
///   session: SessionId,
///   order: SessionOrder,
///   goal: GoalRef,
///   action: ActionRef,
///   tool: Tool(services),
///   parts: List(UserPart),
///   metadata: Json,
/// ) -> RunRequest(services, input, output) {
///   request
///   |> set_session(session)
///   |> set_session_order(order)
///   |> set_goal(goal)
///   |> add_action(action, tool:)
///   |> add_parts(parts)
///   |> set_metadata(metadata)
/// }
/// ```
pub fn set_session_order(
  request: RunRequest(services, input, output),
  order: SessionOrder,
) -> RunRequest(services, input, output) {
  RunRequest(..request, order: Some(order))
}

/// Link independent work to the same goal without sharing its journal.
///
/// ### Bind a goal and an intended action to an existing session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bound_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/action.{type ActionRef}
/// import dream_agent/execution.{
///   type RunRequest, type SessionOrder, add_action, add_parts, set_goal,
///   set_metadata, set_session, set_session_order,
/// }
/// import dream_agent/goal.{type GoalRef}
/// import dream_agent/identity.{type SessionId}
/// import dream_agent/message.{type UserPart}
/// import dream_agent/tool.{type Tool}
/// import gleam/json.{type Json}
///
/// pub fn bound_request(
///   request: RunRequest(services, input, output),
///   session: SessionId,
///   order: SessionOrder,
///   goal: GoalRef,
///   action: ActionRef,
///   tool: Tool(services),
///   parts: List(UserPart),
///   metadata: Json,
/// ) -> RunRequest(services, input, output) {
///   request
///   |> set_session(session)
///   |> set_session_order(order)
///   |> set_goal(goal)
///   |> add_action(action, tool:)
///   |> add_parts(parts)
///   |> set_metadata(metadata)
/// }
/// ```
pub fn set_goal(
  request: RunRequest(services, input, output),
  goal: GoalRef,
) -> RunRequest(services, input, output) {
  RunRequest(..request, goal: Some(goal))
}

/// Bind an intended action separately from its eventual provider call.
///
/// ### Bind a goal and an intended action to an existing session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bound_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/action.{type ActionRef}
/// import dream_agent/execution.{
///   type RunRequest, type SessionOrder, add_action, add_parts, set_goal,
///   set_metadata, set_session, set_session_order,
/// }
/// import dream_agent/goal.{type GoalRef}
/// import dream_agent/identity.{type SessionId}
/// import dream_agent/message.{type UserPart}
/// import dream_agent/tool.{type Tool}
/// import gleam/json.{type Json}
///
/// pub fn bound_request(
///   request: RunRequest(services, input, output),
///   session: SessionId,
///   order: SessionOrder,
///   goal: GoalRef,
///   action: ActionRef,
///   tool: Tool(services),
///   parts: List(UserPart),
///   metadata: Json,
/// ) -> RunRequest(services, input, output) {
///   request
///   |> set_session(session)
///   |> set_session_order(order)
///   |> set_goal(goal)
///   |> add_action(action, tool:)
///   |> add_parts(parts)
///   |> set_metadata(metadata)
/// }
/// ```
pub fn add_action(
  request: RunRequest(services, input, output),
  action: ActionRef,
  tool tool: Tool(services),
) -> RunRequest(services, input, output) {
  RunRequest(..request, actions: [#(action, tool), ..request.actions])
}

/// Append message parts after supplying the required typed input.
///
/// ### Bind a goal and an intended action to an existing session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bound_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/action.{type ActionRef}
/// import dream_agent/execution.{
///   type RunRequest, type SessionOrder, add_action, add_parts, set_goal,
///   set_metadata, set_session, set_session_order,
/// }
/// import dream_agent/goal.{type GoalRef}
/// import dream_agent/identity.{type SessionId}
/// import dream_agent/message.{type UserPart}
/// import dream_agent/tool.{type Tool}
/// import gleam/json.{type Json}
///
/// pub fn bound_request(
///   request: RunRequest(services, input, output),
///   session: SessionId,
///   order: SessionOrder,
///   goal: GoalRef,
///   action: ActionRef,
///   tool: Tool(services),
///   parts: List(UserPart),
///   metadata: Json,
/// ) -> RunRequest(services, input, output) {
///   request
///   |> set_session(session)
///   |> set_session_order(order)
///   |> set_goal(goal)
///   |> add_action(action, tool:)
///   |> add_parts(parts)
///   |> set_metadata(metadata)
/// }
/// ```
pub fn add_parts(
  request: RunRequest(services, input, output),
  parts: List(UserPart),
) -> RunRequest(services, input, output) {
  RunRequest(..request, parts: append(reverse(parts), request.parts))
}

/// Supply private application metadata for acceptance.
///
/// ### Bind a goal and an intended action to an existing session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bound_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/action.{type ActionRef}
/// import dream_agent/execution.{
///   type RunRequest, type SessionOrder, add_action, add_parts, set_goal,
///   set_metadata, set_session, set_session_order,
/// }
/// import dream_agent/goal.{type GoalRef}
/// import dream_agent/identity.{type SessionId}
/// import dream_agent/message.{type UserPart}
/// import dream_agent/tool.{type Tool}
/// import gleam/json.{type Json}
///
/// pub fn bound_request(
///   request: RunRequest(services, input, output),
///   session: SessionId,
///   order: SessionOrder,
///   goal: GoalRef,
///   action: ActionRef,
///   tool: Tool(services),
///   parts: List(UserPart),
///   metadata: Json,
/// ) -> RunRequest(services, input, output) {
///   request
///   |> set_session(session)
///   |> set_session_order(order)
///   |> set_goal(goal)
///   |> add_action(action, tool:)
///   |> add_parts(parts)
///   |> set_metadata(metadata)
/// }
/// ```
pub fn set_metadata(
  request: RunRequest(services, input, output),
  metadata: Json,
) -> RunRequest(services, input, output) {
  RunRequest(..request, metadata: Some(metadata))
}

/// Override selected shape settings for this run.
///
/// ### Supply the required input and run settings <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/ready_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/execution.{
///   type RunRequest, create_request, set_budget, set_input, set_limits,
/// }
/// import dream_agent/limit.{type Budget, type Limits}
///
/// pub fn ready_request(
///   binding: AgentBinding(services, input, output),
///   input: input,
///   limits: Limits,
///   budget: Budget,
/// ) -> RunRequest(services, input, output) {
///   create_request(agent: binding)
///   |> set_input(input)
///   |> set_limits(limits)
///   |> set_budget(budget)
/// }
/// ```
pub fn set_limits(
  request: RunRequest(services, input, output),
  limits: Limits,
) -> RunRequest(services, input, output) {
  RunRequest(..request, controls: config.set_limits(request.controls, limits))
}

/// Set the tree budget for this run independently of inherited budgets.
///
/// ### Supply the required input and run settings <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/ready_request.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/execution.{
///   type RunRequest, create_request, set_budget, set_input, set_limits,
/// }
/// import dream_agent/limit.{type Budget, type Limits}
///
/// pub fn ready_request(
///   binding: AgentBinding(services, input, output),
///   input: input,
///   limits: Limits,
///   budget: Budget,
/// ) -> RunRequest(services, input, output) {
///   create_request(agent: binding)
///   |> set_input(input)
///   |> set_limits(limits)
///   |> set_budget(budget)
/// }
/// ```
pub fn set_budget(
  request: RunRequest(services, input, output),
  budget: Budget,
) -> RunRequest(services, input, output) {
  RunRequest(..request, controls: config.set_budget(request.controls, budget))
}

/// Accept automatic work and return the committed identity immediately.
///
/// ### Return the accepted automatic run ID <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/automatic_run.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{type RunRequest, type RunStore, start_run}
/// import dream_agent/identity.{type RunId}
/// import dream_errors.{type Error}
///
/// pub fn automatic_run(
///   request: RunRequest(services, input, output),
///   commands: RunStore(store, services, input, output),
///   by person: Principal,
/// ) -> Result(RunId, Error(AgentError)) {
///   start_run(request, commands, by: person)
/// }
/// ```
pub fn start_run(
  request: RunRequest(services, input, output),
  commands: RunStore(store, services, input, output),
  by person: Principal,
) -> Result(RunId, Error(AgentError)) {
  use run <- try(start(request, commands, person, Automatic))
  Ok(run.id)
}

/// Accept manual work without authorizing a first step.
///
/// ### Create and advance one manual unit <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/manual_run.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{
///   type Run, type RunRequest, type RunStore, create_run, run_next_step,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn manual_run(
///   request: RunRequest(services, input, output),
///   commands: RunStore(store, services, input, output),
///   by person: Principal,
/// ) -> Result(Run, Error(AgentError)) {
///   use ready <- try(create_run(request, commands, by: person))
///   run_next_step(ready, commands, by: person)
/// }
/// ```
pub fn create_run(
  request: RunRequest(services, input, output),
  commands: RunStore(store, services, input, output),
  by person: Principal,
) -> Result(Run, Error(AgentError)) {
  start(request, commands, person, Manual)
}

/// Observe the first pause or finish. Pass this function directly to a harness
/// that takes a three-argument driver. Use run_agent_until for a caller-selected
/// return condition.
///
/// ### Observe the first pause or finish <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/pause_run.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{
///   type Run, type RunRequest, type RunStore, run_agent,
/// }
/// import dream_errors.{type Error}
///
/// pub fn pause_run(
///   request: RunRequest(services, input, output),
///   commands: RunStore(store, services, input, output),
///   by person: Principal,
/// ) -> Result(Run, Error(AgentError)) {
///   run_agent(request, commands, by: person)
/// }
/// ```
pub fn run_agent(
  request: RunRequest(services, input, output),
  commands: RunStore(store, services, input, output),
  by person: Principal,
) -> Result(Run, Error(AgentError)) {
  run_agent_until(request, commands, by: person, return_when: OnPauseOrFinish)
}

/// Wait for the requested committed transition from the acceptance point.
/// OnFinish waits through pauses. OnPauseOrFinish returns as run_agent does.
///
/// ### Wait for the selected transition <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/observe_run.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{
///   type ReturnWhen, type Run, type RunRequest, type RunStore, run_agent_until,
/// }
/// import dream_errors.{type Error}
///
/// pub fn observe_run(
///   request: RunRequest(services, input, output),
///   commands: RunStore(store, services, input, output),
///   by person: Principal,
///   return_when choice: ReturnWhen,
/// ) -> Result(Run, Error(AgentError)) {
///   run_agent_until(request, commands, by: person, return_when: choice)
/// }
/// ```
pub fn run_agent_until(
  request: RunRequest(services, input, output),
  commands: RunStore(store, services, input, output),
  by person: Principal,
  return_when choice: ReturnWhen,
) -> Result(Run, Error(AgentError)) {
  use first <- try(start(request, commands, person, Automatic))
  case is_observed(first.status, choice) {
    True -> Ok(first)
    False -> handle_wait(commands, first, person, choice)
  }
}

/// Return a scoped lookup miss separately from a storage or policy failure.
///
/// ### Distinguish an absent run from a failed read <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/read_run.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{type Run, type RunStore, load_run}
/// import dream_agent/identity.{type RunId}
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn read_run(
///   id: RunId,
///   commands: RunStore(store, services, input, output),
///   by person: Principal,
/// ) -> Result(Option(Run), Error(AgentError)) {
///   load_run(id, commands, by: person)
/// }
/// ```
pub fn load_run(
  id: RunId,
  commands: RunStore(store, services, input, output),
  by person: Principal,
) -> Result(Option(Run), Error(AgentError)) {
  use found <- try(commands.read(commands.store, id, person))
  case found {
    None -> Ok(None)
    Some(run) -> validate_lookup(run, id, person)
  }
}

/// Read the completed result of an authorized snapshot. Use the trusted
/// binding and codec registered for the producing version, even after a
/// handoff. The caller controls registry scope and access to stored content.
/// An execution result is independent of the assessment.
///
/// ### Decode a completed result with its producing definition <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/read_typed_output.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition, type Registry}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{type Run, get_output}
/// import dream_errors.{type Error}
///
/// pub fn read_typed_output(
///   run: Run,
///   registry: Registry(services),
///   binding: AgentBinding(services, input, output),
///   definition: Definition(input, output),
/// ) -> Result(output, Error(AgentError)) {
///   get_output(run, registry, of: binding, definition:)
/// }
/// ```
pub fn get_output(
  run: Run,
  registry: Registry(services),
  of binding: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
) -> Result(output, Error(AgentError)) {
  use value <- try(require_output(run))
  use Nil <- try(require_definition(run.pin, registry, of: binding, definition:))
  deserialize_output(
    StoredOutput(run.pin, output_to_string(value)),
    binding,
    definition:,
  )
}

/// Request one unit from a manual snapshot. The store must compare the
/// current version and ownership again under lock before dispatch.
///
/// ### Create and advance one manual unit <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/manual_run.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{
///   type Run, type RunRequest, type RunStore, create_run, run_next_step,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn manual_run(
///   request: RunRequest(services, input, output),
///   commands: RunStore(store, services, input, output),
///   by person: Principal,
/// ) -> Result(Run, Error(AgentError)) {
///   use ready <- try(create_run(request, commands, by: person))
///   run_next_step(ready, commands, by: person)
/// }
/// ```
pub fn run_next_step(
  run: Run,
  commands: RunStore(store, services, input, output),
  by person: Principal,
) -> Result(Run, Error(AgentError)) {
  use found <- try(load_run(run.id, commands, by: person))
  use current <- try(require_current(found, run))
  use Nil <- try(validate_manual(current))
  use next <- try(commands.advance(commands.store, current, person))
  use Nil <- try(validate_transition(current, next))
  case next.status {
    Ready -> Error(create_run_error(current.id, RunChanged))
    _ -> Ok(next)
  }
}

/// Apply cancellation or explicit resume inside a trusted transaction.
/// A review or denial cannot reach the writer. A resume returns to ready
/// without dispatching. After commit, interrupt workers for the cancelled
/// version only. Keep private reasons out of public messages.
///
/// ### Apply a change to a checked run snapshot <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_control.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/authorization.{type ManagedResult}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{
///   type ControlStore, type Run, type RunControl, apply_run_control,
/// }
/// import dream_errors.{type Error}
///
/// pub fn control_snapshot(
///   run: Run,
///   store: ControlStore(transaction, caller),
///   by caller: caller,
///   change change: RunControl,
/// ) -> Result(ManagedResult(Run), Error(AgentError)) {
///   apply_run_control(run, store, by: caller, change:)
/// }
/// ```
pub fn apply_run_control(
  run: Run,
  store: ControlStore(transaction, caller),
  by caller: caller,
  change change: RunControl,
) -> Result(ManagedResult(Run), Error(AgentError)) {
  let authority = store.authority
  // The callback verifies the authorized organization before reading the run.
  let checked =
    ManagedStore(..authority, apply: fn(transaction, record) {
      load_control(transaction, record, authority.apply, run)
    })
  use decision <- try(run_authorized(
    get_operation(run.id, change),
    checked,
    by: caller,
  ))
  handle_control(decision, store, change)
}

/// Execute a control transaction and signal the previous version only
/// after an acknowledged cancellation. The driver owns signal delivery.
/// A resumed run remains ready until a separate admission.
///
/// ### Interrupt a worker after cancellation commits <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/control_worker.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/authorization.{type ManagedResult}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{
///   type ControlDriver, type Run, type RunControl, run_control,
/// }
/// import dream_errors.{type Error}
///
/// pub fn control_worker(
///   run: Run,
///   driver: ControlDriver(transaction, caller),
///   by caller: caller,
///   change change: RunControl,
/// ) -> Result(ManagedResult(Run), Error(AgentError)) {
///   run_control(run, driver, by: caller, change:)
/// }
/// ```
pub fn run_control(
  run: Run,
  driver: ControlDriver(transaction, caller),
  by caller: caller,
  change change: RunControl,
) -> Result(ManagedResult(Run), Error(AgentError)) {
  use result <- try(
    driver.transact(fn(store) {
      apply_run_control(run, store, by: caller, change:)
    }),
  )
  case change, result {
    Cancel(_), Applied(_) ->
      driver.interrupt(run.organization, run.id, run.version)
    _, _ -> Nil
  }
  Ok(result)
}

/// Select an inclusive cut. Without an edit this creates a plain branch.
///
/// ### Correct a tool observation on a new branch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/correct_observation.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{
///   type ForkStore, ToolResultEdit, create_fork, fork_request, set_step_edit,
/// }
/// import dream_agent/identity.{type SessionId}
/// import dream_agent/message.{ResultText}
/// import dream_errors.{type Error}
///
/// pub fn correct_observation(
///   session: SessionId,
///   position: Int,
///   correction: String,
///   store: ForkStore(store),
///   editor: Principal,
/// ) -> Result(SessionId, Error(AgentError)) {
///   fork_request(session: session, at: position)
///   |> set_step_edit(ToolResultEdit([ResultText(correction)]))
///   |> create_fork(store, by: editor)
/// }
/// ```
pub fn fork_request(
  session session: SessionId,
  at sequence: Int,
) -> ForkRequest {
  ForkRequest(session, sequence, None)
}

/// Set the replacement at the selected position.
///
/// ### Correct a tool observation on a new branch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/correct_observation.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{
///   type ForkStore, ToolResultEdit, create_fork, fork_request, set_step_edit,
/// }
/// import dream_agent/identity.{type SessionId}
/// import dream_agent/message.{ResultText}
/// import dream_errors.{type Error}
///
/// pub fn correct_observation(
///   session: SessionId,
///   position: Int,
///   correction: String,
///   store: ForkStore(store),
///   editor: Principal,
/// ) -> Result(SessionId, Error(AgentError)) {
///   fork_request(session: session, at: position)
///   |> set_step_edit(ToolResultEdit([ResultText(correction)]))
///   |> create_fork(store, by: editor)
/// }
/// ```
pub fn set_step_edit(request: ForkRequest, edit: StepEdit) -> ForkRequest {
  ForkRequest(..request, edit: Some(edit))
}

/// Create a branch through the harness's store. This never runs a tool or
/// authorizes a subsequent continuation.
///
/// ### Correct a tool observation on a new branch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/correct_observation.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Principal}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/execution.{
///   type ForkStore, ToolResultEdit, create_fork, fork_request, set_step_edit,
/// }
/// import dream_agent/identity.{type SessionId}
/// import dream_agent/message.{ResultText}
/// import dream_errors.{type Error}
///
/// pub fn correct_observation(
///   session: SessionId,
///   position: Int,
///   correction: String,
///   store: ForkStore(store),
///   editor: Principal,
/// ) -> Result(SessionId, Error(AgentError)) {
///   fork_request(session: session, at: position)
///   |> set_step_edit(ToolResultEdit([ResultText(correction)]))
///   |> create_fork(store, by: editor)
/// }
/// ```
pub fn create_fork(
  request: ForkRequest,
  store: ForkStore(store),
  by editor: Principal,
) -> Result(SessionId, Error(AgentError)) {
  use point <- try(store.read(
    store.store,
    request.session,
    request.sequence,
    editor,
  ))
  use Nil <- try(validate_edit(request, point))
  store.save(
    store.store,
    ForkWrite(request.session, request.sequence, editor, request.edit),
  )
}

fn get_operation(id: RunId, change: RunControl) -> Operation {
  case change {
    Cancel(_) -> CancelRun(id)
    Resume -> ResumeRun(id)
  }
}

fn load_control(
  transaction: transaction,
  record: AuditRecord(Operation),
  load: fn(transaction, AuditRecord(Operation)) ->
    Result(ControlScope, Error(AgentError)),
  run: Run,
) -> Result(ControlScope, Error(AgentError)) {
  case record.action.organization == run.organization {
    False -> Error(create_run_error(run.id, RunChanged))
    True -> load(transaction, record) |> validate_control_snapshot(run)
  }
}

fn validate_control_snapshot(
  result: Result(ControlScope, Error(AgentError)),
  run: Run,
) -> Result(ControlScope, Error(AgentError)) {
  use scope <- try(result)
  case scope.current == run {
    True -> Ok(scope)
    False -> Error(create_run_error(run.id, RunChanged))
  }
}

fn handle_control(
  decision: ManagedResult(ControlScope),
  store: ControlStore(transaction, caller),
  change: RunControl,
) -> Result(ManagedResult(Run), Error(AgentError)) {
  case decision {
    AccessDenied(reason) -> Ok(AccessDenied(reason))
    ReviewRequired(approval) -> Ok(ReviewRequired(approval))
    Applied(scope) -> save_control(scope, store, change)
  }
}

fn save_control(
  scope: ControlScope,
  store: ControlStore(transaction, caller),
  change: RunControl,
) -> Result(ManagedResult(Run), Error(AgentError)) {
  use status <- try(get_control_status(scope, change))
  use version <- try(store.save(store.authority.transaction, scope, change))
  let current = scope.current
  let next = Run(..current, status:, version:)
  use Nil <- try(validate_transition(current, next))
  Ok(Applied(next))
}

fn get_control_status(
  scope: ControlScope,
  change: RunControl,
) -> Result(RunStatus, Error(AgentError)) {
  case change, scope.current.status {
    Cancel(_), Finished(_) ->
      Error(create_run_error(scope.current.id, RunChanged))
    Cancel(reason), _ -> Ok(Finished(Cancelled(scope.submitter, reason)))
    Resume, Finished(Cancelled(..)) -> Ok(Ready)
    Resume, _ -> Error(create_run_error(scope.current.id, RunChanged))
  }
}

fn get_identity(person: Principal) -> ReaderId {
  ReaderId(person.organization, person.id)
}

fn validate_recipients(
  readers: List(ReaderId),
  person: Principal,
) -> Result(Nil, Error(AgentError)) {
  case all(readers, is_member(_, person.organization)) {
    True -> Ok(Nil)
    False ->
      Error(
        agent_error_to_dream_error(AgentError(
          None,
          None,
          HistoryDenied("Readers belong to different organizations"),
        )),
      )
  }
}

fn is_member(reader: ReaderId, organization: String) -> Bool {
  reader.organization == organization
}

fn build_request(
  selection: InputSelection(services, input, output),
) -> RunRequest(services, input, output) {
  RunRequest(selection, create_controls(), None, None, None, [], [], None, [])
}

fn require_output(run: Run) -> Result(Output, Error(AgentError)) {
  case run.status {
    Finished(Completed(value)) -> Ok(value)
    Finished(outcome) -> Error(create_run_error(run.id, RunFinished(outcome)))
    Ready | Running | Waiting(_) ->
      Error(create_run_error(run.id, OutputPending))
  }
}

fn output_to_string(value: Output) -> String {
  case value {
    TextOutput(text) -> to_string(string(text))
    JsonOutput(body) -> to_string(body)
  }
}

fn validate_edit(
  request: ForkRequest,
  point: ForkPoint,
) -> Result(Nil, Error(AgentError)) {
  case request.edit, point {
    None, _ -> Ok(Nil)
    Some(_), StartedStep(kind) -> create_edit_error(request.sequence, kind)
    Some(edit), FinishedStep(kind) -> match_edit(request.sequence, kind, edit)
  }
}

fn match_edit(
  sequence: Int,
  kind: StepKind,
  edit: StepEdit,
) -> Result(Nil, Error(AgentError)) {
  case kind, edit {
    UserMessageStep, UserMessageEdit(_)
    | ToolCallStep, ToolResultEdit(_)
    | WorkflowStep, StageOutputEdit(_)
    | ModelCallStep, AssistantTextEdit(_)
    -> Ok(Nil)
    _, _ -> create_edit_error(sequence, kind)
  }
}

fn create_edit_error(
  sequence: Int,
  kind: StepKind,
) -> Result(Nil, Error(AgentError)) {
  Error(
    agent_error_to_dream_error(AgentError(
      None,
      None,
      EditDoesNotFit(sequence, kind),
    )),
  )
}

fn get_session(
  input: InputSelection(services, value, output),
) -> Option(SessionId) {
  case input {
    Supplied(_, _, target) -> target
    Continued(_, session) | ActiveInput(session, _) -> Some(session)
  }
}

fn load_acceptance(
  request: RunRequest(services, input, output),
  commands: RunStore(store, services, input, output),
  person: Principal,
  driver: Driver,
) -> Result(Option(Run), Error(AgentError)) {
  case get_session(request.input), request.source {
    Some(session), Some(source) ->
      find_delivery(
        InputKey(person.organization, session, source),
        commands,
        person,
        driver,
        request,
      )
    _, _ -> Ok(None)
  }
}

fn find_delivery(
  key: InputKey,
  commands: RunStore(store, services, input, output),
  person: Principal,
  driver: Driver,
  request: RunRequest(services, input, output),
) -> Result(Option(Run), Error(AgentError)) {
  use receipt <- try(commands.receipt(commands.store, key, person))
  case receipt {
    None -> Ok(None)
    Some(record) -> validate_delivery(record, key, person, driver, request)
  }
}

fn validate_delivery(
  receipt: Acceptance,
  key: InputKey,
  person: Principal,
  driver: Driver,
  request: RunRequest(services, input, output),
) -> Result(Option(Run), Error(AgentError)) {
  use actions <- try(try_map(reverse(request.actions), build_binding))
  let run = receipt.initial
  let expected_agent = get_original_agent(request.input, run)
  let actual = #(
    receipt.key,
    receipt.person,
    run.organization,
    run.driver,
    run.pin.agent,
    run.goal,
    run.actions,
    run.audience,
  )
  let expected = #(
    key,
    person.id,
    person.organization,
    driver,
    expected_agent,
    request.goal,
    actions,
    RunAudience(get_identity(person), request.readers),
  )
  case
    actual == expected,
    match_target(run, ExistingSession(key.session, request.order)),
    is_initial(driver, run.status)
  {
    True, True, True -> Ok(Some(run))
    _, _, _ ->
      Error(agent_error_to_dream_error(AgentError(None, None, RunChanged)))
  }
}

fn set_target(
  selection: InputSelection(services, input, output),
  session: SessionId,
) -> InputSelection(services, input, output) {
  case selection {
    Supplied(agent, value, _) -> Supplied(agent, value, Some(session))
    Continued(agent, _) -> Continued(agent, session)
    ActiveInput(_, value) -> ActiveInput(session, value)
  }
}

fn get_original_agent(
  selection: InputSelection(services, input, output),
  run: Run,
) -> AgentRef {
  case selection {
    Supplied(agent, _, _) | Continued(agent, _) -> get_agent_ref(agent)
    ActiveInput(_, _) -> run.pin.agent
  }
}

fn find_input(
  agent: AgentBinding(services, input, output),
  value: input,
  target: SessionTarget,
  registry: Registry(services),
) -> Result(SelectedInput(services, input, output), Error(AgentError)) {
  use pin <- try(find_active_pin(get_agent_ref(agent), registry))
  Ok(SelectedInput(agent, value, pin, target, None))
}

fn load_selection(
  request: RunRequest(services, input, output),
  commands: RunStore(store, services, input, output),
  person: Principal,
) -> Result(SelectedInput(services, input, output), Error(AgentError)) {
  case request.input {
    Supplied(agent, value, target) ->
      find_input(
        agent,
        value,
        create_target(target, request.order),
        commands.registry,
      )
    Continued(agent, session) ->
      load_recording(agent, session, commands, request, person)
    ActiveInput(session, value) ->
      load_speaker(session, value, commands, request.order, person)
  }
}

fn load_speaker(
  session: SessionId,
  value: input,
  commands: RunStore(store, services, input, output),
  expected: Option(SessionOrder),
  person: Principal,
) -> Result(SelectedInput(services, input, output), Error(AgentError)) {
  case commands.speaker {
    None ->
      Error(
        agent_error_to_dream_error(AgentError(
          None,
          None,
          HistoryDenied("Session lookup unavailable"),
        )),
      )
    Some(resolve) -> {
      use speaker <- try(resolve(commands.store, session, person))
      validate_speaker(speaker, value, commands.registry, #(
        person,
        session,
        unwrap(expected, speaker.order),
      ))
    }
  }
}

fn validate_speaker(
  speaker: Speaker(services, input, output),
  value: input,
  registry: Registry(services),
  expected: #(Principal, SessionId, SessionOrder),
) -> Result(SelectedInput(services, input, output), Error(AgentError)) {
  case #(speaker.by, speaker.session, speaker.order) == expected {
    False ->
      Error(agent_error_to_dream_error(AgentError(None, None, RunChanged)))
    True -> {
      use pin <- try(find_active_pin(get_agent_ref(speaker.agent), registry))
      use Nil <- try(require_definition(
        pin,
        registry,
        of: speaker.agent,
        definition: speaker.definition,
      ))
      Ok(SelectedInput(
        speaker.agent,
        value,
        pin,
        ActiveSession(speaker.session, speaker.order),
        None,
      ))
    }
  }
}

fn load_recording(
  agent: AgentBinding(services, input, output),
  session: SessionId,
  commands: RunStore(store, services, input, output),
  request: RunRequest(services, input, output),
  person: Principal,
) -> Result(SelectedInput(services, input, output), Error(AgentError)) {
  use recorded <- try(commands.recording(commands.store, session, person))
  let expected = #(
    person.organization,
    session,
    unwrap(request.order, recorded.order),
  )
  let actual = #(
    recorded.key.organization,
    recorded.key.session,
    recorded.order,
  )
  case actual == expected {
    True -> deserialize_recording(recorded, commands.registry, agent)
    False ->
      Error(agent_error_to_dream_error(AgentError(None, None, RunChanged)))
  }
}

fn deserialize_recording(
  recorded: RecordedInput(input, output),
  registry: Registry(services),
  agent: AgentBinding(services, input, output),
) -> Result(SelectedInput(services, input, output), Error(AgentError)) {
  use value <- try(deserialize_input(
    recorded.value,
    registry,
    of: agent,
    definition: recorded.definition,
  ))
  Ok(SelectedInput(
    agent,
    value,
    recorded.value.pin,
    ExistingSession(recorded.key.session, Some(recorded.order)),
    Some(recorded.key.source),
  ))
}

fn start(
  request: RunRequest(services, input, output),
  commands: RunStore(store, services, input, output),
  person: Principal,
  driver: Driver,
) -> Result(Run, Error(AgentError)) {
  use Nil <- try(validate_recipients(request.readers, person))
  use found <- try(load_acceptance(request, commands, person, driver))
  case found {
    Some(run) -> Ok(run)
    None -> submit(request, commands, person, driver)
  }
}

fn submit(
  request: RunRequest(services, input, output),
  commands: RunStore(store, services, input, output),
  person: Principal,
  driver: Driver,
) -> Result(Run, Error(AgentError)) {
  let registry = commands.registry
  use selection <- try(load_selection(request, commands, person))
  let pin = selection.pin
  use tools <- try(find_tools(pin, registry))
  use actions <- try(
    try_map(reverse(request.actions), require_action(_, tools)),
  )
  use inherited <- try(commands.inherited(commands.store, person, pin))
  use controls <- try(require_controls(request.controls, registry, inherited:))
  let submission =
    Submission(
      StartCommand(selection.agent, selection.value, person),
      pin.version,
      driver,
      selection.target,
      controls,
      request.goal,
      actions,
      reverse(request.parts),
      request.metadata,
      request.source,
      selection.previous,
      request.readers,
    )
  use accepted <- try(apply_submission(commands, submission, pin))
  validate_submission(accepted, submission, pin)
}

fn require_tick_message(
  tick: Tick,
  publication: Publication,
) -> Result(Nil, Error(AgentError)) {
  case tick.message == publication.id {
    True -> Ok(Nil)
    False -> Error(create_error(RuleScopeMismatch))
  }
}

fn apply_submission(
  commands: RunStore(store, services, input, output),
  submission: Submission(services, input, output),
  pin: Pin,
) -> Result(Run, Error(AgentError)) {
  use loader <- try(find_sponsor_loader(pin, commands.registry))
  case loader {
    None -> commands.accept(commands.store, submission)
    Some(sponsors) ->
      apply_sponsored_submission(commands, submission, pin, sponsors)
  }
}

fn apply_sponsored_submission(
  commands: RunStore(store, services, input, output),
  submission: Submission(services, input, output),
  pin: Pin,
  sponsors: SponsorLoader(services),
) -> Result(Run, Error(AgentError)) {
  case commands.sponsored {
    None -> Error(create_error(StartRefused("Missing sponsor writer.")))
    Some(writer) -> {
      let source = SubmittedBy(submission.command.by)
      let attempt =
        StartAttempt(commands.store, writer, pin, source, submission)
      use decision <- try(run_sponsored_start(attempt, sponsors))
      require_started_run(decision)
    }
  }
}

fn require_started_run(
  decision: ManagedResult(Run),
) -> Result(Run, Error(AgentError)) {
  case decision {
    Applied(run) -> Ok(run)
    AccessDenied(reason) -> Error(create_error(StartRefused(reason)))
    ReviewRequired(approval) ->
      Error(create_error(StartReviewRequired(approval)))
  }
}

fn authorize_sponsor_change(
  writer: SponsorChangeWriter(transaction, services),
  request: SponsorRecord,
  services: services,
  loader: SponsorLoader(services),
) -> Result(ManagedResult(SponsorStatus), Error(AgentError)) {
  case loader.load(request.by.organization, services) {
    Error(reason) -> {
      let denied =
        SponsorRecord(..request, verdict: Deny("Sponsor lookup failed."))
      use Nil <- try(writer.record(writer.transaction, denied))
      Error(reason)
    }
    Ok(people) -> apply_sponsor_change(writer, request, people)
  }
}

fn apply_sponsor_change(
  writer: SponsorChangeWriter(transaction, services),
  request: SponsorRecord,
  people: List(Principal),
) -> Result(ManagedResult(SponsorStatus), Error(AgentError)) {
  let person = request.by
  case
    all(people, is_current_organization(_, person.organization)),
    any(people, is_current_sponsor(_, person.id))
  {
    True, True ->
      save_sponsor_status(writer, SponsorRecord(..request, verdict: Allow))
    _, _ -> save_sponsor_refusal(writer, request)
  }
}

fn is_current_organization(person: Principal, organization: String) -> Bool {
  person.organization == organization
}

fn is_current_sponsor(person: Principal, id: String) -> Bool {
  person.id == id
}

fn save_sponsor_refusal(
  writer: SponsorChangeWriter(transaction, services),
  request: SponsorRecord,
) -> Result(ManagedResult(SponsorStatus), Error(AgentError)) {
  use Nil <- try(writer.record(writer.transaction, request))
  Ok(AccessDenied("A current sponsor is required."))
}

fn save_sponsor_status(
  writer: SponsorChangeWriter(transaction, services),
  request: SponsorRecord,
) -> Result(ManagedResult(SponsorStatus), Error(AgentError)) {
  use Nil <- try(writer.record(writer.transaction, request))
  use saved <- try(writer.apply(writer.transaction, request))
  case request.change, saved {
    SuspendAgent, StartsSuspended | RestoreAgent, StartsEnabled ->
      Ok(Applied(saved))
    _, _ -> Error(create_error(RuleScopeMismatch))
  }
}

fn run_sponsored_start(
  attempt: StartAttempt(store, services, payload, value),
  sponsors: SponsorLoader(services),
) -> Result(ManagedResult(value), Error(AgentError)) {
  let writer = attempt.writer
  use scope <- try(writer.load(attempt.store, attempt.pin, attempt.source))
  use Nil <- try(validate_start_source(attempt.source, scope.source))
  let organization = get_start_organization(scope.source)
  let checked = StartAttempt(..attempt, source: scope.source)
  case sponsors.load(organization, scope.services) {
    Error(failure) -> save_sponsor_failure(checked, failure)
    Ok(people) -> {
      let authority =
        create_start_authority(attempt.pin, organization, people, scope)
      apply_start_authority(checked, authority)
    }
  }
}

fn validate_start_source(
  expected: StartSource,
  current: StartSource,
) -> Result(Nil, Error(AgentError)) {
  case expected, current {
    SubmittedBy(person), SubmittedBy(active)
      if person.id == active.id && person.organization == active.organization
    -> Ok(Nil)
    ScheduledBy(tick), ScheduledBy(active) if tick == active -> Ok(Nil)
    _, _ -> Error(create_error(RuleScopeMismatch))
  }
}

fn get_start_organization(source: StartSource) -> String {
  case source {
    SubmittedBy(person) -> person.organization
    ScheduledBy(tick) -> tick.organization
  }
}

fn create_start_authority(
  pin: Pin,
  organization: String,
  people: List(Principal),
  scope: StartScope(services),
) -> ManagedAuthority {
  let actor = Actor(AsItself(pin.agent, organization, people), [])
  case people {
    [] -> Inactive(actor, organization, None, "No current sponsors.")
    _ -> get_sponsored_authority(actor, organization, scope)
  }
}

fn get_sponsored_authority(
  actor: Actor,
  organization: String,
  scope: StartScope(services),
) -> ManagedAuthority {
  case scope.status {
    StartsSuspended ->
      Inactive(actor, organization, None, "Independent starts are suspended.")
    StartsEnabled -> Current(actor, organization, None, scope.rules)
  }
}

fn save_missing_sponsorship(
  attempt: StartAttempt(store, services, payload, value),
) -> Result(ManagedResult(value), Error(AgentError)) {
  let organization = get_start_organization(attempt.source)
  let actor = Actor(AsItself(attempt.pin.agent, organization, []), [])
  apply_start_authority(
    attempt,
    Inactive(
      actor,
      organization,
      None,
      "A schedule requires an agent acting as itself.",
    ),
  )
}

fn save_sponsor_failure(
  attempt: StartAttempt(store, services, payload, value),
  failure: Error(AgentError),
) -> Result(ManagedResult(value), Error(AgentError)) {
  let organization = get_start_organization(attempt.source)
  let actor = Actor(AsItself(attempt.pin.agent, organization, []), [])
  let action = Action(Start(attempt.pin.agent), organization, None)
  use Nil <- try(save_start_verdict(
    attempt,
    AuditRecord(actor, action, Deny("Sponsor lookup failed."), InvalidScope),
  ))
  Error(failure)
}

fn apply_start_authority(
  attempt: StartAttempt(store, services, payload, value),
  authority: ManagedAuthority,
) -> Result(ManagedResult(value), Error(AgentError)) {
  let command =
    ManagedStore(attempt, load_start_authority, save_start_verdict, apply_start)
  run_authorized(Start(attempt.pin.agent), command, by: authority)
}

fn load_start_authority(
  _attempt: StartAttempt(store, services, payload, value),
  _operation: Operation,
  authority: ManagedAuthority,
) -> Result(ManagedAuthority, Error(AgentError)) {
  Ok(authority)
}

fn save_start_verdict(
  attempt: StartAttempt(store, services, payload, value),
  record: AuditRecord(Operation),
) -> Result(Nil, Error(AgentError)) {
  // The schedule rule change is audited once. Keep failures of identity
  // or sponsorship distinct from a tick that current policy simply skips.
  case attempt.source, record.verdict, record.basis {
    ScheduledBy(_), Deny(_), basis if basis != InvalidScope -> Ok(Nil)
    _, _, _ ->
      attempt.writer.record(attempt.store, attempt.pin, attempt.source, record)
  }
}

fn apply_start(
  attempt: StartAttempt(store, services, payload, value),
  record: AuditRecord(Operation),
) -> Result(value, Error(AgentError)) {
  attempt.writer.accept(
    attempt.store,
    attempt.pin,
    attempt.source,
    attempt.payload,
    record,
  )
}

fn require_action(
  pair: #(ActionRef, Tool(services)),
  tools: List(Tool(services)),
) -> Result(ActionBinding, Error(AgentError)) {
  case contains(tools, pair.1) {
    False ->
      Error(
        agent_error_to_dream_error(AgentError(None, None, ToolBindingMismatch)),
      )
    True -> build_binding(pair)
  }
}

fn build_binding(
  pair: #(ActionRef, Tool(services)),
) -> Result(ActionBinding, Error(AgentError)) {
  use definition <- try(get_definition(pair.1))
  Ok(ActionBinding(pair.0, definition))
}

fn create_target(
  session: Option(SessionId),
  order: Option(SessionOrder),
) -> SessionTarget {
  case session {
    Some(id) -> ExistingSession(id, order)
    None -> NewSession(unwrap(order, SharedOrder))
  }
}

fn validate_submission(
  run: Run,
  submission: Submission(services, input, output),
  pin: Pin,
) -> Result(Run, Error(AgentError)) {
  let expected = #(
    submission.command.by.organization,
    pin,
    submission.driver,
    submission.goal,
    submission.actions,
    RunAudience(get_identity(submission.command.by), submission.readers),
  )
  let actual = #(
    run.organization,
    run.pin,
    run.driver,
    run.goal,
    run.actions,
    run.audience,
  )
  case
    actual == expected,
    match_target(run, submission.target),
    is_initial(run.driver, run.status)
  {
    True, True, True -> Ok(run)
    _, _, _ ->
      Error(agent_error_to_dream_error(AgentError(None, None, RunChanged)))
  }
}

fn match_target(run: Run, target: SessionTarget) -> Bool {
  case target {
    NewSession(order) -> run.order == order
    ExistingSession(id, None) -> run.session_id == id
    ExistingSession(id, Some(order)) | ActiveSession(id, order) ->
      #(run.session_id, run.order) == #(id, order)
  }
}

fn is_initial(driver: Driver, status: RunStatus) -> Bool {
  case driver, status {
    Manual, Ready -> True
    Manual, _ -> False
    Automatic, Ready -> False
    Automatic, _ -> True
  }
}

fn is_observed(status: RunStatus, choice: ReturnWhen) -> Bool {
  case status, choice {
    Finished(_), _ -> True
    Waiting(_), OnPauseOrFinish -> True
    _, _ -> False
  }
}

fn handle_wait(
  commands: RunStore(store, services, input, output),
  first: Run,
  person: Principal,
  choice: ReturnWhen,
) -> Result(Run, Error(AgentError)) {
  use next <- try(commands.await(commands.store, first, choice, person))
  use Nil <- try(validate_transition(first, next))
  case is_observed(next.status, choice) {
    True -> Ok(next)
    False -> Error(create_run_error(first.id, RunChanged))
  }
}

fn validate_lookup(
  run: Run,
  id: RunId,
  person: Principal,
) -> Result(Option(Run), Error(AgentError)) {
  case #(run.id, run.organization) == #(id, person.organization) {
    True -> Ok(Some(run))
    False -> Error(create_run_error(id, RunChanged))
  }
}

fn require_current(
  found: Option(Run),
  expected: Run,
) -> Result(Run, Error(AgentError)) {
  case found {
    None -> Error(create_run_error(expected.id, RunNotFound))
    Some(current) if current == expected -> Ok(current)
    Some(_) -> Error(create_run_error(expected.id, RunChanged))
  }
}

fn validate_manual(run: Run) -> Result(Nil, Error(AgentError)) {
  case run.driver, run.status {
    _, Finished(outcome) ->
      Error(create_run_error(run.id, RunFinished(outcome)))
    Manual, Ready | Manual, Running -> Ok(Nil)
    _, _ -> Error(create_run_error(run.id, RunChanged))
  }
}

fn validate_transition(
  first: Run,
  next: Run,
) -> Result(Nil, Error(AgentError)) {
  let original = #(
    first.id,
    first.organization,
    first.session_id,
    first.order,
    first.driver,
    first.goal,
    first.actions,
    first.audience,
  )
  let updated = #(
    next.id,
    next.organization,
    next.session_id,
    next.order,
    next.driver,
    next.goal,
    next.actions,
    next.audience,
  )
  case original == updated, first.version != next.version {
    True, True -> Ok(Nil)
    _, _ -> Error(create_run_error(first.id, RunChanged))
  }
}

@internal
pub fn create_run_error(id: RunId, reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(Some(id), None, reason))
}
