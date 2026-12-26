//// Typed workflow steps over a harness-owned journal and scheduler. The
//// journal admits a group under current authority and stores each result
//// separately. A worker may only resume the child previously admitted for
//// its position. No workflow code issues a second effect on replay.

import dream_access.{type Matcher}
import dream_agent/access.{type ToolRef}
import dream_agent/action.{type BusinessPrecondition}
import dream_agent/agent.{
  type Agent, type AgentBinding, add_link, create_workflow_agent, get_agent,
  get_agent_ref, get_path, validate_content,
}
import dream_agent/config.{
  type Branch as Participant, type Definition, type Pin, type Registry,
  type StoredInput, type StoredOutput, Pin, StoredInput, create_stage_target,
  deserialize_input, deserialize_output, parse_output, require_contract,
  require_definition, serialize_input,
}
import dream_agent/decision.{type Decision, type DecisionVersion}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/execution.{type InputKey, type Run, InputKey, InputSource}
import dream_agent/failure.{
  type ScriptError, type WorkflowFailure, AgentNotAllowed, ExpectedRouteChoices,
  InvalidReviewCount, InvalidScriptDuration, InvalidScriptHeap,
  InvalidScriptWork, InvalidStringBudget, InvalidSuccessCount,
  InvalidWorkInterval, ScriptDiverged, ScriptFailed, ScriptHostFailed,
  ScriptIdentityChanged, WorkflowChanged, WorkflowIncomplete,
  WorkflowResultMissing, WorkflowUnavailable,
}
import dream_agent/guardrail.{InputText, OutputText}
import dream_agent/identity.{
  type DecisionId, type DefinitionVersion, type RunId, type SessionId, RunId,
}
import dream_agent/internal/agent/contract.{create_contract}
import dream_agent/internal/agent/stages.{
  type Branch, type JoinOrder, type Receipt, type Requirement, type Routing,
  type Target as StageTarget, AnyOutcome, Batch, Branch, ByCommit, ByPosition,
  Child, Destination, Every, Minimum, Scatter, Script, Selected,
}
import dream_agent/internal/provider/problem.{create_error}

import dream_agent/limit.{RoundLimit}
import dream_agent/message.{type ToolResult}
import dream_agent/outcome.{
  type Outcome, type Wait, ConfigInvalid, DefinitionUnavailable,
  IncompatibleAnswer, InvalidStepReply, RunChanged, Running, StoppedAtLimit,
  WaitingForDecision, WaitingForTimer, WorkflowFailed, WrongStep,
}
import dream_agent/question.{
  type Answer, type Question, FormQuestion, build_question_request,
  create_question_policy, get_form_definition, validate_answer,
}
import dream_agent/replay.{
  type Access, type Binding, type Content, type Effect, type Entry, type Replay,
  Available, Finished, PendingEffect, Removed, StageInvocation, UseRecorded,
  WorkflowInvocation, build_replay,
}
import dream_agent/subagent.{type Parent}
import dream_agent/topic.{type MessageId}
import dream_agent/turn.{
  type ParallelWork, type PublicationWork, type State, apply_reply, create_reply,
  get_batch, get_child, get_managed_batch, get_publication, get_request_input,
  get_request_position,
}
import dream_errors.{type Error}
import dream_uuid.{to_string as uuid_to_string}
import gleam/dict.{
  type Dict, delete, fold, from_list, get, map_values, size, upsert,
}
import gleam/dynamic.{type Dynamic}
import gleam/dynamic/decode.{
  type DecodeError, type Decoder, run as decode_result,
}
import gleam/erlang/process.{type Pid}
import gleam/int.{to_string as int_to_string}
import gleam/json.{type Json, int, null, preprocessed_array, string, to_string}
import gleam/list.{
  drop, filter_map, first, index_map, length, map, repeat, reverse, strict_zip,
  take, try_fold, try_map,
}
import gleam/option.{type Option, None, Some}
import gleam/result.{map as gleam_result_map, map_error, try}
import gleam/set.{type Set, contains, insert, new}
import gleam/time/calendar.{utc_offset}
import gleam/time/duration.{type Duration, to_seconds_and_nanoseconds}
import gleam/time/timestamp.{type Timestamp, to_rfc3339}

/// The binding and codecs keep the original output type until projection.
/// Each helper may return a different type in the same script.
pub opaque type ScriptHelper(services) {
  ScriptHelper(
    resolve: fn(Registry(services)) -> Result(Pin, Error(AgentError)),
    read: fn(StoredOutput) -> Result(String, Error(AgentError)),
  )
}

/// One registered child at its original position in a script call.
pub type ScriptAssignment {
  /// Resolve aliases before submitting any part of a group.
  ScriptAssignment(alias: String, target: Pin, message: String)
}

/// Preserve the requested operation even for a group of one.
pub type ScriptDispatch {
  /// One child returns one string.
  AssignOne(child: ScriptAssignment)
  /// Schedule together and report in input order.
  AssignGroup(children: List(ScriptAssignment))
}

/// The harness commits each operation under the current parent claim.
/// Start a monitored job for child work and reply with committed results.
/// A fresh reply function is scoped to each call. Keep authorization,
/// admission, tree budgets and cancellation under the harness supervisor.
pub type ScriptJournal(services) {
  /// Only named helpers with matching registered definitions may run.
  ScriptJournal(
    steps: StepJournal,
    registry: Registry(services),
    helpers: Dict(String, ScriptHelper(services)),
    start: fn(
      Parent,
      StepKey,
      ScriptDispatch,
      fn(Result(List(StoredOutput), Nil)) -> Nil,
    ) -> Result(Pid, Nil),
  )
}

// Check the immutable registry outside Lua. Retain only the declared
// helpers and their output readers in the heap-limited worker.
type ScriptTarget {
  ScriptTarget(
    pin: Result(Pin, Error(AgentError)),
    read: fn(StoredOutput) -> Result(String, Error(AgentError)),
  )
}

type ScriptHost {
  ScriptHost(
    steps: StepJournal,
    helpers: Dict(String, ScriptTarget),
    start: fn(
      Parent,
      StepKey,
      ScriptDispatch,
      fn(Result(List(StoredOutput), Nil)) -> Nil,
    ) -> Result(Pid, Nil),
  )
}

/// Exact source and its harness-assigned revision. Store the source in a
/// protected body. Never substitute a newer version during reconstruction.
pub type ScriptDefinition {
  /// Resolve the original body using the current reader's authority.
  ScriptDefinition(version: DefinitionVersion, source: String)
}

/// An ordered prefix of committed host calls, distinct from an execution attempt.
pub type ScriptHistory {
  /// Each member belongs to the same parent run, workflow and script.
  ScriptHistory(
    step: StepKey,
    definition: Content(ScriptDefinition),
    access: Access,
    calls: List(ScriptRecord),
  )
}

/// One committed request and its answer. The order in the history identifies
/// the one-based call number, and the key independently identifies the slot.
pub type ScriptRecord {
  /// Preserve the complete arguments, including the resolved helper pins.
  ScriptRecord(step: StepKey, access: Access, fact: Content(ScriptFact))
}

/// Keep the request and its result together so a clock cannot answer a note.
pub type ScriptFact {
  /// A committed journal time.
  ScriptClock(at: Timestamp)
  /// A note already appended.
  ScriptLog(text: String)
  /// A completed child or group, with every output in argument order.
  ScriptChildren(dispatch: ScriptDispatch, outputs: List(StoredOutput))
}

type ScriptMailbox

type ScriptRequest {
  ScriptSingle(#(String, String))
  ScriptGroup(List(#(String, String)))
  ScriptTime
  ScriptNote(String)
}

type ScriptReply {
  ScriptValue(String)
  ScriptRecorded
  ScriptJob(Pid)
  ScriptOutputs(List(String))
  JournalProblem(Error(AgentError))
}

/// Trusted evidence for one exact worker. A missing record proves no cause.
pub type ScriptTermination {
  /// A matching heap enforcement record exists.
  ConfirmedHeapStop
  /// A matching cancellation record exists.
  ConfirmedCancellation
  /// No conclusive record exists.
  Unconfirmed
}

/// The active execution clock and sampled computation budget for Lua.
/// Heap space is measured in VM words for this worker.
pub opaque type ScriptBudget {
  /// Checked integer values for the interpreter.
  ScriptBudget(
    milliseconds: Int,
    reductions: Int,
    interval: Int,
    heap_words: Int,
    string_bytes: Int,
  )
}

type StageBranch(input, output) {
  StageBranch(target: StageTarget, definition: Definition(input, output))
}

type ParallelPlan(services, output) {
  ParallelPlan(
    order: JoinOrder,
    plan: Plan,
    readers: List(BranchReader(#(Int, String))),
    advance: fn(List(#(Int, String))) ->
      Result(State(services, output), Error(AgentError)),
  )
}

/// The logical call within a particular run and version. Its identity
/// survives changes of owner. Include loop iterations in the supplied key.
pub type StepKey {
  /// The registered parent pin identifies the definition of the workflow.
  StepKey(organization: String, run: RunId, workflow: Pin, key: String)
}

/// A named operation in the same namespace as a named child plan.
/// Keep arguments in the removable request payload, never in the key.
pub type StepOperation {
  /// Schedule one timer at admission. Preserve its original due time.
  Delay(duration: Duration)
  /// Reconstruct the registered question and its original reviewer.
  QuestionFor(question: Question, reviewer: Matcher)
  /// Record the time supplied by the harness.
  ReadTime
  /// Commit one note to this call position.
  RecordNote(text: String)
  /// Record random data supplied by the harness.
  ReadRandom
  /// Resolve the exact registered tool and current authority before use.
  InvokeTool(action: ToolAction)
}

/// Identity of an intended write, independent of any attempt or owner.
pub type ToolAction {
  /// Keep the exact arguments, precondition and approved revision together.
  ToolAction(
    tool: ToolRef,
    effect: Effect,
    arguments: Json,
    precondition: Option(BusinessPrecondition),
  )
}

/// The expected operation at the named position in a pinned workflow.
pub type StepPlan {
  /// Preserve the original scope and request through every reload.
  StepPlan(step: StepKey, operation: StepOperation)
}

/// One durable observation. Return only committed data and reconcile
/// unfinished actions independently of the original external dispatch.
pub type StepFact {
  /// Keep the same absolute wake-up through every ownership change.
  TimerDue(until: Timestamp)
  /// The timer transaction completed.
  TimerElapsed
  /// The original question is still waiting for consumption.
  QuestionOpen(id: DecisionId)
  /// Read the answer from the committed decision consumption.
  QuestionAnswered(id: DecisionId, answer: Answer)
  /// The clock value recorded at this key.
  ObservedTime(at: Timestamp)
  /// The note was committed at this step.
  NoteRecorded
  /// Preserve exactly the bytes that were sampled.
  ObservedRandom(bytes: BitArray)
  /// Return a completed tool result or the outstanding effect and evidence.
  ToolEntry(entry: Entry(ToolResult))
}

/// A read under current authority. An absent operation is distinct from
/// one whose required body has been removed.
pub type StepSnapshot {
  /// Return None only when there is no journal entry at this key.
  StepSnapshot(plan: StepPlan, access: Access, fact: Option(Content(StepFact)))
}

/// The harness owns the current parent and durable operations.
pub type StepJournal {
  /// Open only an absent step, under the current tree lock. A concurrent
  /// admission must not dispatch again. Commit before exposing a result.
  StepJournal(
    parent: Parent,
    load: fn(Parent, StepPlan) -> Result(StepSnapshot, Error(AgentError)),
    start: fn(Parent, StepPlan) -> Result(Nil, Error(AgentError)),
  )
}

/// A typed observation. Creating a step never starts work.
pub opaque type Step(value) {
  Step(
    key: String,
    operation: StepOperation,
    read: fn(StepPlan, StepFact) -> Result(StepResult(value), Error(AgentError)),
  )
}

/// Pausing a workflow does not produce a value.
pub type StepResult(value) {
  /// Use the recorded observation.
  StepDone(value)
  /// Park on the existing timer or decision.
  StepPaused(on: Wait)
}

/// Match the exact assignment plan when recording a branch failure.
pub type AssignmentRule {
  /// Every assigned branch must succeed.
  AllRequired
  /// Use the same declared policy as the partial assignment.
  PartialSuccess(policy: SuccessPolicy)
}

/// Choose whether a group must produce successful outputs.
pub type SuccessPolicy {
  /// Require a positive number of successes within the assigned group.
  AtLeast(count: Int)
  /// Accept an empty output list even if every branch failed.
  BestEffort
}

/// Keep the single call distinct from a parallel group with one input.
pub type Position {
  /// A sequential invocation.
  Single
  /// A child at a typed stage position, separate from user-supplied names.
  Stage
  /// The selected target. Resolve the choice through its classifier slot.
  Routed(classifier: Pin, choice_key: String)
  /// An original input position, independent of completion order.
  Parallel(index: Int)
  /// One registered agent in an ordered group sharing the same typed input.
  Assigned(index: Int, pin: Pin)
  /// Preserve the explicit success requirement across recovery.
  Partial(index: Int, pin: Pin, require: SuccessPolicy)
  /// A review of one exact preceding stage.
  Reviewing(writer: Writer)
  /// Continue in the original writer session with the admitted verdict.
  Revising(receipt: FeedbackReceipt)
}

/// The preceding stage from a currently authorized journal read.
pub type Writer {
  /// Preserve the original definition and session across handoffs.
  Writer(organization: String, run: RunId, session: SessionId, pin: Pin)
}

/// A suggestion to the harness. Check round policy and authority before delivery.
pub type ReviewAction {
  /// Continue with the original draft.
  DraftAccepted
  /// Use this stable delivery key for the verdict in the writer session.
  ReturnFeedback(key: InputKey)
}

/// Private evidence for one round. Keep draft and verdict in removable content.
pub type ReviewRound(draft, verdict) {
  /// The reviewer is the child that produced this verdict.
  ReviewRound(
    step: StepKey,
    writer: Writer,
    draft: draft,
    reviewer: RunId,
    verdict: verdict,
    action: ReviewAction,
  )
}

/// A private result for the next review, with the new writer run.
pub type Revision(draft) {
  /// Preserve the session and pinned writer definition across drafts.
  Revision(writer: Writer, draft: draft)
}

/// A private admission receipt. A position records acceptance, not execution.
pub type FeedbackReceipt {
  /// Return the original position on a freshly authorized replay.
  FeedbackReceipt(
    step: StepKey,
    writer: Writer,
    key: InputKey,
    accepted_position: Int,
  )
}

/// A private round from the authorized journal and its admission evidence.
pub type ReviewRecord(draft, verdict) {
  /// Read the receipt under the same snapshot as the round.
  ReviewRecord(
    round: ReviewRound(draft, verdict),
    receipt: Option(FeedbackReceipt),
  )
}

/// The last confirmed state. No variant grants permission to dispatch.
pub type ReviewProgress(draft, verdict) {
  /// Continue with the exact draft the reviewer accepted.
  AcceptedDraft(draft: draft)
  /// Check policy and reconcile the feedback key before admission.
  FeedbackPending(round: ReviewRound(draft, verdict))
  /// Feedback was admitted. Recover the writer step before doing more work.
  AwaitingRevision(receipt: FeedbackReceipt)
}

/// A reusable typed reviewer and its feedback target. The original writer
/// must accept the verdict and return the same draft type.
pub opaque type RevisionStage(services, draft, verdict) {
  RevisionStage(
    writer: Target(services, verdict, draft),
    reviewer: Target(services, draft, verdict),
    accepted: fn(verdict) -> Bool,
    rounds: Int,
  )
}

/// Bind both reads and writes to the current parent and scoped authority.
/// A missing receipt means the verdict has not been delivered. Report
/// inaccessible or removed evidence as an error. The writer must recheck
/// the pinned round policy under lock and return an existing receipt on replay.
pub type FeedbackJournal(draft, verdict) {
  /// Use the original review identity as the atomic admission key.
  FeedbackJournal(
    load: fn(Parent, ReviewRound(draft, verdict)) ->
      Result(Option(FeedbackReceipt), Error(AgentError)),
    commit: fn(Parent, ReviewRound(draft, verdict)) ->
      Result(FeedbackReceipt, Error(AgentError)),
  )
}

/// Private, authorized evidence in original review order.
pub type RevisionResult(draft, verdict) {
  /// Only a positive verdict permits automatic continuation.
  RevisionAccepted(draft: draft, history: List(ReviewRecord(draft, verdict)))
  /// The final verdict rejected the draft. Leave the next decision to the harness.
  ReviewBoundary(history: List(ReviewRecord(draft, verdict)))
}

/// The removable request for a person to review the rejected drafts.
pub type ReviewRequest(draft, verdict) {
  /// Pin the automated reviewer separately from the human assignment.
  ReviewRequest(
    step: StepKey,
    reviewer: Pin,
    answered_by: Matcher,
    history: List(ReviewRecord(draft, verdict)),
  )
}

/// An answer to the exact request shown to an authorized person.
pub type ReviewAnswer {
  /// Use the draft's original one-based position.
  AcceptDraft(number: Int)
  /// Send the final rejected verdict back to its writer for another review.
  SendFeedback
  /// End the run at the original review limit.
  StopReview
}

/// Preserve the decision and the version at which the answer was committed.
pub type ReviewReply {
  /// A missing body does not reopen an answered decision.
  ReviewReply(
    id: DecisionId,
    version: DecisionVersion,
    answer: Content(ReviewAnswer),
  )
}

/// A private read of the durable question, after checking current authority.
pub type ReviewSnapshot(draft, verdict) {
  /// Only an open question has no reply. Fail closed on cancellation.
  ReviewSnapshot(
    access: Access,
    decision: Decision(Content(ReviewRequest(draft, verdict))),
    reply: Option(ReviewReply),
  )
}

/// The trusted adapter locks the current parent, verifies every round
/// against its source and opens or reads the same keyed decision atomically.
pub type ReviewJournal(draft, verdict) {
  /// Check access to the whole request on each call. Use the decision queue
  /// to validate the selected answer and current reviewer at commit time.
  ReviewJournal(
    open_or_load: fn(Parent, ReviewRequest(draft, verdict)) ->
      Result(ReviewSnapshot(draft, verdict), Error(AgentError)),
  )
}

/// The committed choice. Replaying a choice does not repeat an effect.
pub type ReviewResolution(draft, verdict) {
  /// Continue with the exact draft shown at this position.
  DraftSelected(number: Int, draft: draft)
  /// Reconcile this round's feedback key before returning it to the writer.
  FeedbackRequested(round: ReviewRound(draft, verdict))
  /// Use this terminal outcome when committing the run.
  ReviewStopped(outcome: Outcome)
}

type ReviewDriver(services, draft, verdict) {
  ReviewDriver(
    flow: Workflow(services),
    stage: RevisionStage(services, draft, verdict),
    writer_key: String,
    review_key: String,
    journal: FeedbackJournal(draft, verdict),
  )
}

type RoundState(draft, verdict) {
  RoundState(
    number: Int,
    original: Revision(draft),
    previous: Option(ReviewCursor(draft, verdict)),
    reversed: List(ReviewRecord(draft, verdict)),
  )
}

type ReviewCursor(draft, verdict) {
  ReviewCursor(
    progress: ReviewProgress(draft, verdict),
    steps: Set(StepKey),
    children: Set(RunId),
  )
}

/// The pinned route and complete ordered request. Store argument bodies in
/// removable payloads. Missing data cannot establish a match for replay.
pub type Plan {
  /// Persist even an empty group before returning its empty result.
  Plan(step: StepKey, agent: Pin, inputs: List(#(Position, String)))
}

/// Durable progress under the exact plan. Return one state per input in
/// its original order. The child's own journal governs any effect recovery.
pub type Progress {
  /// No child has yet been admitted for this position.
  Unstarted
  /// Resume this child after checking the current owner and authority.
  Started(child: RunId)
  /// A committed success or typed failure. Removal keeps the terminal fact.
  Recorded(
    child: RunId,
    result: Content(Result(StoredOutput, Error(AgentError))),
  )
}

/// Resolve the registered version and audience again for each read.
pub type Snapshot {
  /// Read all three facts in the same authorized transaction.
  Snapshot(plan: Plan, access: Access, progress: List(Progress))
}

/// The authorized transaction must bind exactly these facts before dispatch.
pub type Invocation {
  /// Allocate a child and record its identity atomically, or retrieve
  /// the same admission if another owner committed first.
  Begin(step: StepKey, position: Position, input: StoredInput)
  /// Continue only the original admitted child.
  Continue(step: StepKey, position: Position, input: StoredInput, child: RunId)
}

/// A child outcome, including its original typed error.
pub type Report {
  /// Return infrastructure errors outside this value. Their outcome is uncertain.
  Report(child: RunId, result: Result(StoredOutput, Error(AgentError)))
}

/// A committed child result for the authorized harness, in input order.
pub type BranchReport(output) {
  /// Preserve the child identity even for repeated inputs and failures.
  BranchReport(child: RunId, result: Result(output, Error(AgentError)))
}

/// An authorized snapshot under the registered group success requirement.
pub type RequiredGroup(output) {
  /// Work remains and the success requirement is still possible.
  RequiredPending
  /// The requirement was met. Successful outputs follow input order.
  RequiredComplete(outputs: List(output))
  /// All recorded failures and the remaining active children in input order.
  RequiredFailed(
    failures: List(#(RunId, Error(AgentError))),
    cancel: List(RunId),
  )
}

/// A request to close admission and stop only active siblings.
/// Never trust this value as authority. Recheck the exact plan, failed
/// children and current sibling states in the cancellation transaction.
pub type GroupStop {
  /// Keep private errors out of the request. The plan contains private inputs.
  GroupStop(plan: Plan, failed: List(RunId), cancel: List(RunId))
}

// Bind each local decoder before entering the common journal path.
// A composed stage can supply its own reader without retaining the
// input type or reconstructing a child from a display name.
type BranchReader(output) {
  BranchReader(
    read: fn(Progress, StepKey) ->
      Result(BranchReport(output), Error(AgentError)),
  )
}

type RequiredState(output) {
  RequiredState(
    step: StepKey,
    outputs: List(output),
    failures: List(#(RunId, Error(AgentError))),
    running: List(RunId),
    pending: Bool,
  )
}

/// An admitted unit of scheduling. The scheduler receives the function
/// that drives and commits each worker before it returns.
pub opaque type Work {
  Work(parent: Parent, invocation: Invocation, runner: Runner)
}

/// Use the parent's current tree claim and version in both transactions.
/// Commit a new child and its position before dispatch. On recovery, look
/// up the existing child. Save the report with its own admission and audit.
pub type Runner {
  /// An error outside Report requires reconciliation through the journal.
  Runner(
    run: fn(Parent, Invocation) -> Result(Report, Error(AgentError)),
    save: fn(Parent, Invocation, Report) -> Result(Nil, Error(AgentError)),
  )
}

/// A typed workflow context. Supply a trusted journal and the harness
/// scheduler. Respect child admission and budgets at actual dispatch.
pub type Workflow(services) {
  /// Open or recover the complete plan under lock. Recheck read permission
  /// on every load. Schedule only the supplied work and join its completions.
  Workflow(
    parent: Parent,
    registry: Registry(services),
    load: fn(Parent, Plan) -> Result(Snapshot, Error(AgentError)),
    runner: Runner,
    schedule: fn(List(Work), fn(Work) -> Result(Nil, Error(AgentError))) ->
      Result(Nil, Error(AgentError)),
  )
}

type Target(services, input, output) {
  Target(
    binding: AgentBinding(services, input, output),
    definition: Definition(input, output),
  )
}

type Pending {
  Pending(
    parent: Parent,
    step: StepKey,
    agent: Pin,
    runner: Runner,
    children: Set(RunId),
    jobs: List(Work),
  )
}

/// A voter returns one typed choice and its supporting reason. The entire
/// encoded ballot remains in the private child result.
pub type Ballot(choice, reason) {
  /// Only the choice contributes to the tally.
  Ballot(choice: choice, reason: reason)
}

/// Bind one voter and the exact codec for its ballot.
pub type Voter(services, input, choice, reason) =
  #(
    AgentBinding(services, input, Ballot(choice, reason)),
    Definition(input, Ballot(choice, reason)),
  )

/// Every panel has at least one voter. The first position has no extra weight.
pub type Voters(services, input, choice, reason) {
  /// Keep the declared positions even if a binding occurs again.
  Voters(
    first: Voter(services, input, choice, reason),
    others: List(Voter(services, input, choice, reason)),
  )
}

type Election(input, choice, reason) {
  Election(
    voters: Dict(Int, Definition(input, Ballot(choice, reason))),
    veto: Set(choice),
    tie: choice,
  )
}

type Count(choice) {
  Counting(Dict(choice, Int))
  Decided(choice)
}

type Leader(choice) {
  Leader(count: Int, choice: choice)
}

/// Read the original durable commit order of the recorded voter children.
/// Bind this reader and the workflow load to the same authorized snapshot.
/// Commit the order with each ballot under the tree lock. Close new admissions
/// on the first veto. Late reports remain part of the ordered evidence.
pub type VoteOrder =
  fn(Parent, Plan) -> Result(List(RunId), Error(AgentError))

type VoteRead {
  VoteRead(
    states: List(Progress),
    order: List(RunId),
    parts: List(#(Int, String)),
    pending: Pending,
    decided: Bool,
  )
}

type BallotEntry =
  #(Progress, BranchReader(#(Int, String)))

type BallotCursor =
  #(Dict(RunId, BallotEntry), List(#(Int, String)))

/// Identify a delay independently of the time the owner restarts.
///
/// ### Recover workflow observations <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/workflow_observations.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Matcher}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/question.{type Answer, type Question}
/// import dream_agent/workflow.{
///   type Step, type StepJournal, type StepResult, ask_step, current_time_step,
///   random_step, run_step, wait_step,
/// }
/// import dream_errors.{type Error}
/// import gleam/time/duration.{type Duration}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn follow_up(delay: Duration) -> Step(Nil) {
///   wait_step(key: "follow-up", for: delay)
/// }
///
/// pub fn ask_owner(question: Question, reviewer: Matcher) -> Step(Answer) {
///   ask_step(key: "owner", question:, answered_by: reviewer)
/// }
///
/// pub fn observed_at(
///   journal: StepJournal,
/// ) -> Result(StepResult(Timestamp), Error(AgentError)) {
///   current_time_step(key: "observed") |> run_step(journal)
/// }
///
/// pub fn sample(
///   journal: StepJournal,
/// ) -> Result(StepResult(BitArray), Error(AgentError)) {
///   random_step(key: "sample") |> run_step(journal)
/// }
/// ```
pub fn wait_step(key key: String, for delay: Duration) -> Step(Nil) {
  Step(key, Delay(delay), get_timer)
}

/// Ask for data from a reviewer. An answer never grants permission.
///
/// ### Recover workflow observations <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/workflow_observations.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Matcher}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/question.{type Answer, type Question}
/// import dream_agent/workflow.{
///   type Step, type StepJournal, type StepResult, ask_step, current_time_step,
///   random_step, run_step, wait_step,
/// }
/// import dream_errors.{type Error}
/// import gleam/time/duration.{type Duration}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn follow_up(delay: Duration) -> Step(Nil) {
///   wait_step(key: "follow-up", for: delay)
/// }
///
/// pub fn ask_owner(question: Question, reviewer: Matcher) -> Step(Answer) {
///   ask_step(key: "owner", question:, answered_by: reviewer)
/// }
///
/// pub fn observed_at(
///   journal: StepJournal,
/// ) -> Result(StepResult(Timestamp), Error(AgentError)) {
///   current_time_step(key: "observed") |> run_step(journal)
/// }
///
/// pub fn sample(
///   journal: StepJournal,
/// ) -> Result(StepResult(BitArray), Error(AgentError)) {
///   random_step(key: "sample") |> run_step(journal)
/// }
/// ```
pub fn ask_step(
  key key: String,
  question question: Question,
  answered_by reviewer: Matcher,
) -> Step(Answer) {
  Step(key, QuestionFor(question, reviewer), get_answer)
}

/// Read a time once for this workflow position.
///
/// ### Recover workflow observations <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/workflow_observations.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Matcher}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/question.{type Answer, type Question}
/// import dream_agent/workflow.{
///   type Step, type StepJournal, type StepResult, ask_step, current_time_step,
///   random_step, run_step, wait_step,
/// }
/// import dream_errors.{type Error}
/// import gleam/time/duration.{type Duration}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn follow_up(delay: Duration) -> Step(Nil) {
///   wait_step(key: "follow-up", for: delay)
/// }
///
/// pub fn ask_owner(question: Question, reviewer: Matcher) -> Step(Answer) {
///   ask_step(key: "owner", question:, answered_by: reviewer)
/// }
///
/// pub fn observed_at(
///   journal: StepJournal,
/// ) -> Result(StepResult(Timestamp), Error(AgentError)) {
///   current_time_step(key: "observed") |> run_step(journal)
/// }
///
/// pub fn sample(
///   journal: StepJournal,
/// ) -> Result(StepResult(BitArray), Error(AgentError)) {
///   random_step(key: "sample") |> run_step(journal)
/// }
/// ```
pub fn current_time_step(key key: String) -> Step(Timestamp) {
  Step(key, ReadTime, get_time)
}

/// Replay the original bytes from the application's random source.
///
/// ### Recover workflow observations <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/workflow_observations.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Matcher}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/question.{type Answer, type Question}
/// import dream_agent/workflow.{
///   type Step, type StepJournal, type StepResult, ask_step, current_time_step,
///   random_step, run_step, wait_step,
/// }
/// import dream_errors.{type Error}
/// import gleam/time/duration.{type Duration}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn follow_up(delay: Duration) -> Step(Nil) {
///   wait_step(key: "follow-up", for: delay)
/// }
///
/// pub fn ask_owner(question: Question, reviewer: Matcher) -> Step(Answer) {
///   ask_step(key: "owner", question:, answered_by: reviewer)
/// }
///
/// pub fn observed_at(
///   journal: StepJournal,
/// ) -> Result(StepResult(Timestamp), Error(AgentError)) {
///   current_time_step(key: "observed") |> run_step(journal)
/// }
///
/// pub fn sample(
///   journal: StepJournal,
/// ) -> Result(StepResult(BitArray), Error(AgentError)) {
///   random_step(key: "sample") |> run_step(journal)
/// }
/// ```
pub fn random_step(key key: String) -> Step(BitArray) {
  Step(key, ReadRandom, get_random)
}

/// Recover or admit a step and return its committed observation.
/// The journal must recheck authority at admission and on every load.
///
/// ### Recover workflow observations <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/workflow_observations.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Matcher}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/question.{type Answer, type Question}
/// import dream_agent/workflow.{
///   type Step, type StepJournal, type StepResult, ask_step, current_time_step,
///   random_step, run_step, wait_step,
/// }
/// import dream_errors.{type Error}
/// import gleam/time/duration.{type Duration}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn follow_up(delay: Duration) -> Step(Nil) {
///   wait_step(key: "follow-up", for: delay)
/// }
///
/// pub fn ask_owner(question: Question, reviewer: Matcher) -> Step(Answer) {
///   ask_step(key: "owner", question:, answered_by: reviewer)
/// }
///
/// pub fn observed_at(
///   journal: StepJournal,
/// ) -> Result(StepResult(Timestamp), Error(AgentError)) {
///   current_time_step(key: "observed") |> run_step(journal)
/// }
///
/// pub fn sample(
///   journal: StepJournal,
/// ) -> Result(StepResult(BitArray), Error(AgentError)) {
///   random_step(key: "sample") |> run_step(journal)
/// }
/// ```
pub fn run_step(
  step: Step(value),
  journal: StepJournal,
) -> Result(StepResult(value), Error(AgentError)) {
  let plan = build_operation(journal.parent, step.key, step.operation)
  use Nil <- try(validate_request(step.operation))
  use saved <- try(load_fact(plan, journal))
  step.read(plan, saved.0)
}

/// Run a registered tool through the journal. A pending action yields
/// recovery instructions. A missing receipt never triggers another write.
///
/// ### Check a workflow effect <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/workflow_receipt.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/message.{type ToolResult}
/// import dream_agent/replay.{type Replay}
/// import dream_agent/workflow.{type StepJournal, type ToolAction, run_tool_step}
/// import dream_errors.{type Error}
///
/// pub fn check_write(
///   action: ToolAction,
///   journal: StepJournal,
/// ) -> Result(Replay(ToolResult), Error(AgentError)) {
///   run_tool_step(action, journal, key: "write")
/// }
/// ```
pub fn run_tool_step(
  action: ToolAction,
  journal: StepJournal,
  key key: String,
) -> Result(Replay(ToolResult), Error(AgentError)) {
  let plan = build_operation(journal.parent, key, InvokeTool(action))
  use saved <- try(load_fact(plan, journal))
  use entry <- try(require_tool_entry(saved.0, plan.step, action.effect))
  Ok(build_replay(
    entry,
    pinned: create_named_binding(plan.step),
    under: saved.1,
  ))
}

/// Use the same named slot as a child group. A changed kind must conflict
/// with that group instead of silently allocating a second position.
///
/// ### Keep the original workflow position <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/workflow_position.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/workflow.{type StepPlan, operation_to_key}
///
/// pub fn journal_position(plan: StepPlan) -> String {
///   operation_to_key(plan)
/// }
/// ```
pub fn operation_to_key(plan: StepPlan) -> String {
  get_group_key(plan.step, False)
}

/// Store this value as the parent workflow_key alongside the pinned
/// definition and run. Keep the complete plan in its protected payload.
///
/// ### Derive separate group and child journal keys <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/workflow_keys.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/workflow.{
///   type Invocation, type Plan, invocation_to_key, plan_to_key,
/// }
///
/// pub fn journal_keys(plan: Plan, call: Invocation) -> #(String, String) {
///   #(plan_to_key(plan), invocation_to_key(call))
/// }
/// ```
pub fn plan_to_key(plan: Plan) -> String {
  get_group_key(plan.step, is_stage(plan))
}

/// Store the child position independently of the group and the child's
/// server. Preserve the exact serialized key through completion and replay.
///
/// ### Derive separate group and child journal keys <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/workflow_keys.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/workflow.{
///   type Invocation, type Plan, invocation_to_key, plan_to_key,
/// }
///
/// pub fn journal_keys(plan: Plan, call: Invocation) -> #(String, String) {
///   #(plan_to_key(plan), invocation_to_key(call))
/// }
/// ```
pub fn invocation_to_key(call: Invocation) -> String {
  let position = case call.position {
    Single | Stage | Routed(..) | Reviewing(_) | Revising(_) -> null()
    Parallel(index) | Assigned(index, _) | Partial(index, _, _) -> int(index)
  }
  preprocessed_array([
    step_to_json(call.step, is_positional(call.position)),
    position,
  ])
  |> to_string
}

/// Append a typed group. Register every exact binding and definition.
/// A list result cannot serve as a finite route classifier.
///
/// ### Compose and recover typed checks <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/parallel_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, type AgentBinding, agent}
/// import dream_agent/config.{type Definition, type StoredInput}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/subagent.{type Parent}
/// import dream_agent/turn.{type ParallelWork, type State}
/// import dream_agent/workflow.{
///   type AssignmentRule, type GroupStop, type Workflow, add_parallel_stage,
///   get_parallel_stage, run_parallel_stage, stop_failed_stage,
/// }
/// import dream_errors.{type Error}
///
/// pub fn parallel_checks(
///   checks: List(
///     #(AgentBinding(services, String, String), Definition(String, String)),
///   ),
///   rule: AssignmentRule,
/// ) -> Result(Agent(services, String, List(String)), Error(AgentError)) {
///   agent(name: "checks") |> add_parallel_stage(checks, rule:)
/// }
///
/// pub fn inspect_checks(
///   work: ParallelWork,
/// ) -> #(String, AssignmentRule, List(StoredInput)) {
///   get_parallel_stage(work)
/// }
///
/// pub fn advance_checks(
///   state: State(services, output),
///   flow: Workflow(services),
///   stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
/// ) -> Result(State(services, output), Error(AgentError)) {
///   run_parallel_stage(state, flow, stop:)
/// }
///
/// pub fn close_checks(
///   state: State(services, output),
///   flow: Workflow(services),
///   stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
/// ) -> Result(Nil, Error(AgentError)) {
///   stop_failed_stage(state, flow, stop:)
/// }
/// ```
pub fn add_parallel_stage(
  agent: Agent(services, input, middle),
  agents: List(
    #(AgentBinding(services, middle, output), Definition(middle, output)),
  ),
  rule rule: AssignmentRule,
) -> Result(Agent(services, input, List(output)), Error(AgentError)) {
  use policy <- try(get_assignment_policy(rule, length(agents)))
  let branches = map(agents, create_stage_branch)
  let definitions = index_map(branches, create_slot)
  let requirement = create_requirement(policy)
  // Retain the typed encoders and indexed readers locally for this single stage.
  Ok(add_link(
    agent,
    Child(
      map(branches, get_target),
      require_scalar,
      fn(value) { build_batch(value, branches, requirement) },
      fn(receipt) { parse_join(receipt, definitions) },
    ),
  ))
}

/// Count each ballot once. A configured veto settles the result in commit
/// order. Without a veto, wait for every ballot and resolve a tied lead with
/// the caller's choice. The harness owns the voters and approval policy.
///
/// ### Count committed ballots <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/voting_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, agent}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/turn.{type State}
/// import dream_agent/workflow.{
///   type VoteOrder, type Voters, type Workflow, add_vote_stage, load_vote_stage,
///   run_vote_stage,
/// }
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn elect(
///   panel: Voters(services, input, choice, reason),
///   veto: List(choice),
///   tie: choice,
/// ) -> Agent(services, input, choice) {
///   agent(name: "panel") |> add_vote_stage(panel, veto:, tie:)
/// }
///
/// pub fn inspect_vote(
///   state: State(services, output),
///   flow: Workflow(services),
///   order: VoteOrder,
/// ) -> Result(Option(State(services, output)), Error(AgentError)) {
///   load_vote_stage(state, flow, load_order: order)
/// }
///
/// pub fn advance_vote(
///   state: State(services, output),
///   flow: Workflow(services),
///   order: VoteOrder,
/// ) -> Result(State(services, output), Error(AgentError)) {
///   run_vote_stage(state, flow, load_order: order)
/// }
/// ```
pub fn add_vote_stage(
  agent: Agent(services, input, middle),
  voters: Voters(services, middle, choice, reason),
  veto veto: List(choice),
  tie tie: choice,
) -> Agent(services, input, choice) {
  let branches = map([voters.first, ..voters.others], create_stage_branch)
  let election =
    Election(
      from_list(index_map(branches, create_slot)),
      set.from_list(veto),
      tie,
    )
  // The stage keeps the panel codecs and policy with the registered definition.
  add_link(
    agent,
    Child(
      map(branches, get_target),
      require_scalar,
      fn(value) { build_vote_batch(value, branches, election) },
      fn(receipt) { parse_vote(receipt, election) },
    ),
  )
}

/// Check the vote without scheduling. In the ballot transaction, use the
/// decided result to close admission before publishing any outcome. Return
/// None while more votes are needed. Never infer commit order from slot order.
///
/// ### Count committed ballots <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/voting_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, agent}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/turn.{type State}
/// import dream_agent/workflow.{
///   type VoteOrder, type Voters, type Workflow, add_vote_stage, load_vote_stage,
///   run_vote_stage,
/// }
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn elect(
///   panel: Voters(services, input, choice, reason),
///   veto: List(choice),
///   tie: choice,
/// ) -> Agent(services, input, choice) {
///   agent(name: "panel") |> add_vote_stage(panel, veto:, tie:)
/// }
///
/// pub fn inspect_vote(
///   state: State(services, output),
///   flow: Workflow(services),
///   order: VoteOrder,
/// ) -> Result(Option(State(services, output)), Error(AgentError)) {
///   load_vote_stage(state, flow, load_order: order)
/// }
///
/// pub fn advance_vote(
///   state: State(services, output),
///   flow: Workflow(services),
///   order: VoteOrder,
/// ) -> Result(State(services, output), Error(AgentError)) {
///   run_vote_stage(state, flow, load_order: order)
/// }
/// ```
pub fn load_vote_stage(
  state: State(services, output),
  flow: Workflow(services),
  load_order load_order: VoteOrder,
) -> Result(Option(State(services, output)), Error(AgentError)) {
  use stage <- try(create_parallel_plan(state, flow))
  use current <- try(load_votes(stage, flow, load_order))
  case current.decided {
    True -> result.map(stage.advance(current.parts), Some)
    False -> Ok(None)
  }
}

/// Resume only unfinished voters. A committed veto can end the stage without
/// any further dispatch. The scheduler may return at that decision. Retain
/// later evidence without submitting a second decision.
///
/// ### Count committed ballots <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/voting_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, agent}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/turn.{type State}
/// import dream_agent/workflow.{
///   type VoteOrder, type Voters, type Workflow, add_vote_stage, load_vote_stage,
///   run_vote_stage,
/// }
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn elect(
///   panel: Voters(services, input, choice, reason),
///   veto: List(choice),
///   tie: choice,
/// ) -> Agent(services, input, choice) {
///   agent(name: "panel") |> add_vote_stage(panel, veto:, tie:)
/// }
///
/// pub fn inspect_vote(
///   state: State(services, output),
///   flow: Workflow(services),
///   order: VoteOrder,
/// ) -> Result(Option(State(services, output)), Error(AgentError)) {
///   load_vote_stage(state, flow, load_order: order)
/// }
///
/// pub fn advance_vote(
///   state: State(services, output),
///   flow: Workflow(services),
///   order: VoteOrder,
/// ) -> Result(State(services, output), Error(AgentError)) {
///   run_vote_stage(state, flow, load_order: order)
/// }
/// ```
pub fn run_vote_stage(
  state: State(services, output),
  flow: Workflow(services),
  load_order load_order: VoteOrder,
) -> Result(State(services, output), Error(AgentError)) {
  use stage <- try(create_parallel_plan(state, flow))
  use before <- try(load_votes(stage, flow, load_order))
  case before.decided {
    True -> stage.advance(before.parts)
    False -> run_voters(stage, flow, load_order, before)
  }
}

/// Apply one pinned worker to each item. Preserve the input positions even
/// when values repeat. All positions must succeed. Drive the resulting
/// NeedParallel with the same ordered replies or run_parallel_stage.
///
/// ### Check every item in a list <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/map_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, type AgentBinding, agent}
/// import dream_agent/config.{type Definition}
/// import dream_agent/workflow.{add_map_stage}
///
/// pub fn check_items(
///   worker: AgentBinding(services, item, checked),
///   codec: Definition(item, checked),
/// ) -> Agent(services, List(item), List(checked)) {
///   agent(name: "checks") |> add_map_stage(worker, definition: codec)
/// }
/// ```
pub fn add_map_stage(
  agent: Agent(services, input, List(item)),
  worker: AgentBinding(services, item, output),
  definition definition: Definition(item, output),
) -> Agent(services, input, List(output)) {
  let branch = create_stage_branch(#(worker, definition))
  // The stage stores both callbacks with the registered worker codec.
  add_link(
    agent,
    Child(
      [branch.target],
      require_scalar,
      fn(values) { build_mapped_batch(values, branch) },
      fn(receipt) { parse_mapped_outputs(receipt, definition) },
    ),
  )
}

/// Inspect the original key, success rule and ordered inputs in a local harness.
/// Resolve current access separately before executing a branch.
///
/// ### Compose and recover typed checks <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/parallel_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, type AgentBinding, agent}
/// import dream_agent/config.{type Definition, type StoredInput}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/subagent.{type Parent}
/// import dream_agent/turn.{type ParallelWork, type State}
/// import dream_agent/workflow.{
///   type AssignmentRule, type GroupStop, type Workflow, add_parallel_stage,
///   get_parallel_stage, run_parallel_stage, stop_failed_stage,
/// }
/// import dream_errors.{type Error}
///
/// pub fn parallel_checks(
///   checks: List(
///     #(AgentBinding(services, String, String), Definition(String, String)),
///   ),
///   rule: AssignmentRule,
/// ) -> Result(Agent(services, String, List(String)), Error(AgentError)) {
///   agent(name: "checks") |> add_parallel_stage(checks, rule:)
/// }
///
/// pub fn inspect_checks(
///   work: ParallelWork,
/// ) -> #(String, AssignmentRule, List(StoredInput)) {
///   get_parallel_stage(work)
/// }
///
/// pub fn advance_checks(
///   state: State(services, output),
///   flow: Workflow(services),
///   stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
/// ) -> Result(State(services, output), Error(AgentError)) {
///   run_parallel_stage(state, flow, stop:)
/// }
///
/// pub fn close_checks(
///   state: State(services, output),
///   flow: Workflow(services),
///   stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
/// ) -> Result(Nil, Error(AgentError)) {
///   stop_failed_stage(state, flow, stop:)
/// }
/// ```
pub fn get_parallel_stage(
  work: ParallelWork,
) -> #(String, AssignmentRule, List(StoredInput)) {
  let #(key, batch) = get_batch(work)
  #(key, get_rule(batch.rule), map(batch.branches, serialize_stage_input))
}

/// Advance the registered group from authorized journal evidence. Supply the
/// same transaction-bound cancellation writer as the group runner.
///
/// ### Compose and recover typed checks <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/parallel_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, type AgentBinding, agent}
/// import dream_agent/config.{type Definition, type StoredInput}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/subagent.{type Parent}
/// import dream_agent/turn.{type ParallelWork, type State}
/// import dream_agent/workflow.{
///   type AssignmentRule, type GroupStop, type Workflow, add_parallel_stage,
///   get_parallel_stage, run_parallel_stage, stop_failed_stage,
/// }
/// import dream_errors.{type Error}
///
/// pub fn parallel_checks(
///   checks: List(
///     #(AgentBinding(services, String, String), Definition(String, String)),
///   ),
///   rule: AssignmentRule,
/// ) -> Result(Agent(services, String, List(String)), Error(AgentError)) {
///   agent(name: "checks") |> add_parallel_stage(checks, rule:)
/// }
///
/// pub fn inspect_checks(
///   work: ParallelWork,
/// ) -> #(String, AssignmentRule, List(StoredInput)) {
///   get_parallel_stage(work)
/// }
///
/// pub fn advance_checks(
///   state: State(services, output),
///   flow: Workflow(services),
///   stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
/// ) -> Result(State(services, output), Error(AgentError)) {
///   run_parallel_stage(state, flow, stop:)
/// }
///
/// pub fn close_checks(
///   state: State(services, output),
///   flow: Workflow(services),
///   stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
/// ) -> Result(Nil, Error(AgentError)) {
///   stop_failed_stage(state, flow, stop:)
/// }
/// ```
pub fn run_parallel_stage(
  state: State(services, output),
  flow: Workflow(services),
  stop stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(State(services, output), Error(AgentError)) {
  use stage <- try(create_parallel_plan(state, flow))
  use Nil <- try(require_positional(stage.order))
  use joined <- try(run_required_plan(flow, stage.plan, stage.readers, stop))
  apply_stage_join(stage, joined)
}

/// Recheck a parallel stage in the transaction saving a branch failure.
/// The loader and stop writer must share that transaction and its tree lock.
///
/// ### Compose and recover typed checks <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/parallel_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, type AgentBinding, agent}
/// import dream_agent/config.{type Definition, type StoredInput}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/subagent.{type Parent}
/// import dream_agent/turn.{type ParallelWork, type State}
/// import dream_agent/workflow.{
///   type AssignmentRule, type GroupStop, type Workflow, add_parallel_stage,
///   get_parallel_stage, run_parallel_stage, stop_failed_stage,
/// }
/// import dream_errors.{type Error}
///
/// pub fn parallel_checks(
///   checks: List(
///     #(AgentBinding(services, String, String), Definition(String, String)),
///   ),
///   rule: AssignmentRule,
/// ) -> Result(Agent(services, String, List(String)), Error(AgentError)) {
///   agent(name: "checks") |> add_parallel_stage(checks, rule:)
/// }
///
/// pub fn inspect_checks(
///   work: ParallelWork,
/// ) -> #(String, AssignmentRule, List(StoredInput)) {
///   get_parallel_stage(work)
/// }
///
/// pub fn advance_checks(
///   state: State(services, output),
///   flow: Workflow(services),
///   stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
/// ) -> Result(State(services, output), Error(AgentError)) {
///   run_parallel_stage(state, flow, stop:)
/// }
///
/// pub fn close_checks(
///   state: State(services, output),
///   flow: Workflow(services),
///   stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
/// ) -> Result(Nil, Error(AgentError)) {
///   stop_failed_stage(state, flow, stop:)
/// }
/// ```
pub fn stop_failed_stage(
  state: State(services, output),
  flow: Workflow(services),
  stop stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(Nil, Error(AgentError)) {
  use stage <- try(create_parallel_plan(state, flow))
  use Nil <- try(require_positional(stage.order))
  use states <- try(load_progress(flow, stage.plan))
  use _verified <- try(build_pending(flow, stage.plan, states))
  use status <- try(build_required_result(states, stage.plan, stage.readers))
  use _closed <- try(apply_group_stop(status, flow.parent, stage.plan, stop))
  Ok(Nil)
}

/// Advance a managed child stage from its own committed receipt. Restore
/// the parent state with its run UUID as the execution reference. Supply
/// the current authorized workflow and tree claim on each advance.
///
/// ### Advance one registered child stage <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/advance_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/turn.{type State}
/// import dream_agent/workflow.{type Workflow, run_stage}
/// import dream_errors.{type Error}
///
/// pub fn advance_stage(
///   state: State(services, output),
///   flow: Workflow(services),
/// ) -> Result(State(services, output), Error(AgentError)) {
///   run_stage(state, flow)
/// }
/// ```
pub fn run_stage(
  state: State(services, output),
  flow: Workflow(services),
) -> Result(State(services, output), Error(AgentError)) {
  use work <- try(get_child(state))
  let run = flow.parent.run
  let step = StepKey(run.organization, run.id, run.pin, work.key)
  let pin = Pin(work.target.agent, work.target.version)
  use Nil <- try(require_execution(step, work.execution))
  use Nil <- try(require_contract(run.pin, flow.registry, work.parent))
  use Nil <- try(require_contract(pin, flow.registry, work.target.contract))
  let position = create_stage_position(work.target.routing, step.key)
  let plan = Plan(step, pin, [#(position, to_string(work.input))])
  use results <- try(run_group(flow, plan))
  use progress <- try(first(results) |> map_error(invalid_group(_, step)))
  use result <- try(get_report(progress, step))
  case result.pin == pin {
    True -> work.advance(result.body)
    False -> Error(workflow_error(step, WorkflowChanged(step.key)))
  }
}

/// Check the execution and registered parent before exposing private work.
/// The trusted writer must reconcile the original plan, enforce current
/// authority and return the committed message identity under the same key.
///
///
/// ### Commit a registered publication <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/advance_publication.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/subagent.{type Parent}
/// import dream_agent/topic.{type MessageId}
/// import dream_agent/turn.{type PublicationWork, type State}
/// import dream_agent/workflow.{type StepKey, type Workflow, run_publication_step}
/// import dream_errors.{type Error}
///
/// pub fn advance_publication(
///   state: State(services, output),
///   flow: Workflow(services),
///   save: fn(Parent, StepKey, PublicationWork) ->
///     Result(MessageId, Error(AgentError)),
/// ) {
///   run_publication_step(state, flow, save:)
/// }
/// ```
pub fn run_publication_step(
  state: State(services, output),
  flow: Workflow(services),
  save save: fn(Parent, StepKey, PublicationWork) ->
    Result(MessageId, Error(AgentError)),
) -> Result(State(services, output), Error(AgentError)) {
  use #(contract, request) <- try(get_publication(state))
  let run = flow.parent.run
  let work = get_request_input(request)
  let step = StepKey(run.organization, run.id, run.pin, work.key)
  use Nil <- try(require_execution(
    step,
    get_request_position(request).execution,
  ))
  use Nil <- try(require_contract(run.pin, flow.registry, contract))
  use accepted <- try(save(flow.parent, step, work))
  apply_reply(state, create_reply(request, result: Ok(accepted)))
}

/// Create a text workflow for ordinary agent registration. The callback
/// belongs to this local definition. Persist its version and input only.
///
/// ### Run a workflow under its registered version <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered_workflow.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef}
/// import dream_agent/agent.{type AgentBinding, create_binding}
/// import dream_agent/config.{type Definition, type StoredInput}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/workflow.{type Workflow, run_workflow, workflow}
/// import dream_errors.{type Error}
///
/// pub fn run_report(
///   flow: Workflow(services),
///   input: StoredInput,
///   binding: AgentBinding(services, String, String),
///   definition: Definition(String, String),
/// ) -> Result(String, Error(AgentError)) {
///   run_workflow(flow, input:, agent: binding, definition:, run: report)
/// }
///
/// pub fn register_report(
///   reference: AgentRef,
/// ) -> AgentBinding(services, String, String) {
///   workflow(name: "report", run: report)
///   |> create_binding(reference:)
/// }
///
/// fn report(_flow: Workflow(services), topic: String) {
///   Ok("Report for " <> topic)
/// }
/// ```
pub fn workflow(
  name name: String,
  run run: fn(Workflow(services), String) -> Result(String, Error(AgentError)),
) -> Agent(services, String, String) {
  create_workflow_agent(name, create_contract(run, Nil))
}

/// On first execution and recovery supply the same callback used for
/// registration. Check its identity and both codecs before reading input.
/// The harness supplies the authorized running parent. Fence child work
/// and completion in the journal against its live claim and budget.
///
/// ### Run a workflow under its registered version <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/registered_workflow.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef}
/// import dream_agent/agent.{type AgentBinding, create_binding}
/// import dream_agent/config.{type Definition, type StoredInput}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/workflow.{type Workflow, run_workflow, workflow}
/// import dream_errors.{type Error}
///
/// pub fn run_report(
///   flow: Workflow(services),
///   input: StoredInput,
///   binding: AgentBinding(services, String, String),
///   definition: Definition(String, String),
/// ) -> Result(String, Error(AgentError)) {
///   run_workflow(flow, input:, agent: binding, definition:, run: report)
/// }
///
/// pub fn register_report(
///   reference: AgentRef,
/// ) -> AgentBinding(services, String, String) {
///   workflow(name: "report", run: report)
///   |> create_binding(reference:)
/// }
///
/// fn report(_flow: Workflow(services), topic: String) {
///   Ok("Report for " <> topic)
/// }
/// ```
pub fn run_workflow(
  flow: Workflow(services),
  input input: StoredInput,
  agent binding: AgentBinding(services, String, String),
  definition definition: Definition(String, String),
  run run: fn(Workflow(services), String) -> Result(String, Error(AgentError)),
) -> Result(String, Error(AgentError)) {
  let parent = flow.parent.run
  let agent = get_agent(binding)
  use Nil <- try(require_workflow_parent(parent, input))
  use Nil <- try(require_callback(get_path(agent), create_contract(run, Nil)))
  use text <- try(deserialize_input(
    input,
    flow.registry,
    of: binding,
    definition:,
  ))
  use Nil <- try(validate_content(agent, InputText(text)))
  use result <- try(run(flow, text))
  use Nil <- try(validate_content(agent, OutputText(result)))
  Ok(result)
}

/// Execute one named child or recover its committed output.
///
/// ### Reuse a named workflow result <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_review.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/workflow.{type Workflow, run_agent_step}
/// import dream_errors.{type Error}
///
/// pub fn run_review(
///   flow: Workflow(services),
///   reviewer: AgentBinding(services, input, output),
///   definition: Definition(input, output),
///   draft: input,
/// ) -> Result(output, Error(AgentError)) {
///   run_agent_step(
///     flow,
///     key: "review",
///     agent: reviewer,
///     definition:,
///     input: draft,
///   )
/// }
/// ```
pub fn run_agent_step(
  flow: Workflow(services),
  key key: String,
  agent binding: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
  input value: input,
) -> Result(output, Error(AgentError)) {
  let target = Target(binding, definition)
  use plan <- try(create_plan(flow, key, target, [#(Single, value)]))
  use outputs <- try(run_plan(flow, plan, target))
  first(outputs) |> map_error(invalid_group(_, plan.step))
}

/// Save each child as it finishes. Reassemble the committed results in
/// input order, including when two children received the same value.
///
/// ### Journal parallel results independently <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_research.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/workflow.{type Workflow, run_parallel_steps}
/// import dream_errors.{type Error}
///
/// pub fn run_research(
///   flow: Workflow(services),
///   researcher: AgentBinding(services, input, output),
///   definition: Definition(input, output),
///   questions: List(input),
/// ) -> Result(List(output), Error(AgentError)) {
///   run_parallel_steps(
///     flow,
///     key: "research",
///     agent: researcher,
///     definition:,
///     inputs: questions,
///   )
/// }
/// ```
pub fn run_parallel_steps(
  flow: Workflow(services),
  key key: String,
  agent binding: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
  inputs values: List(input),
) -> Result(List(output), Error(AgentError)) {
  let target = Target(binding, definition)
  use plan <- try(create_plan(
    flow,
    key,
    target,
    index_map(values, create_argument),
  ))
  run_plan(flow, plan, target)
}

/// Run or recover the same group as run_parallel_steps. Return each
/// committed child outcome to the harness. A failed journal read, lost
/// permission, missing result or invalid output fails the entire read.
/// The caller chooses how to combine the reports. Keep them private.
///
/// ### Recover every branch outcome <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/research_reports.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/workflow.{
///   type BranchReport, type Workflow, run_parallel_reports,
/// }
/// import dream_errors.{type Error}
///
/// pub fn research_reports(
///   flow: Workflow(services),
///   researcher: AgentBinding(services, input, output),
///   definition: Definition(input, output),
///   questions: List(input),
/// ) -> Result(List(BranchReport(output)), Error(AgentError)) {
///   run_parallel_reports(
///     flow,
///     key: "research",
///     agent: researcher,
///     definition:,
///     inputs: questions,
///   )
/// }
/// ```
pub fn run_parallel_reports(
  flow: Workflow(services),
  key key: String,
  agent binding: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
  inputs values: List(input),
) -> Result(List(BranchReport(output)), Error(AgentError)) {
  let target = Target(binding, definition)
  use plan <- try(create_plan(
    flow,
    key,
    target,
    index_map(values, create_argument),
  ))
  use progress <- try(run_group(flow, plan))
  try_map(progress, deserialize_branch(_, plan.step, target))
}

/// Inspect an all-required group without dispatch. A failure takes precedence
/// over pending work. Keep errors private. Stop new admission and request
/// cancellation only for the listed active children under current authority.
/// Recheck the parent, child and ownership generation at the write. This
/// snapshot neither cancels work nor reverses committed effects.
///
/// ### Check required branches before scheduling <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/required_research.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/workflow.{
///   type RequiredGroup, type Workflow, load_required_group,
/// }
/// import dream_errors.{type Error}
///
/// pub fn required_research(
///   flow: Workflow(services),
///   researcher: AgentBinding(services, input, output),
///   definition: Definition(input, output),
///   questions: List(input),
/// ) -> Result(RequiredGroup(output), Error(AgentError)) {
///   load_required_group(
///     flow,
///     key: "research",
///     agent: researcher,
///     definition:,
///     inputs: questions,
///   )
/// }
/// ```
pub fn load_required_group(
  flow: Workflow(services),
  key key: String,
  agent binding: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
  inputs values: List(input),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  let target = Target(binding, definition)
  use plan <- try(create_plan(
    flow,
    key,
    target,
    index_map(values, create_argument),
  ))
  load_required_result(flow, plan, target)
}

/// Recover a required failure under fresh read authority without starting
/// another child. Invoke the trusted stop transaction even if only unstarted
/// work remains. A successful result describes the observation before the
/// write. The adapter must make repeated requests safe across restarts.
///
/// ### Stop siblings after a required failure <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/stop_research.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/subagent.{type Parent}
/// import dream_agent/workflow.{
///   type GroupStop, type RequiredGroup, type Workflow, stop_failed_group,
/// }
/// import dream_errors.{type Error}
///
/// pub fn stop_research(
///   flow: Workflow(services),
///   researcher: AgentBinding(services, input, output),
///   definition: Definition(input, output),
///   questions: List(input),
///   stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
/// ) -> Result(RequiredGroup(output), Error(AgentError)) {
///   stop_failed_group(
///     flow,
///     key: "research",
///     agent: researcher,
///     definition:,
///     inputs: questions,
///     stop:,
///   )
/// }
/// ```
pub fn stop_failed_group(
  flow: Workflow(services),
  key key: String,
  agent binding: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
  inputs values: List(input),
  stop stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  let target = Target(binding, definition)
  use plan <- try(create_plan(
    flow,
    key,
    target,
    index_map(values, create_argument),
  ))
  use status <- try(load_required_result(flow, plan, target))
  apply_group_stop(status, flow.parent, plan, stop)
}

/// Schedule unfinished siblings only after validating every recorded
/// result. A failure before or after scheduling invokes the trusted stop
/// writer. The runner must fence admission atomically when saving the
/// first failure. Treat a scheduler error as uncertain progress.
///
/// ### Drive a required group through the scheduler <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/drive_research.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/subagent.{type Parent}
/// import dream_agent/workflow.{
///   type GroupStop, type RequiredGroup, type Workflow, run_required_group,
/// }
/// import dream_errors.{type Error}
///
/// pub fn drive_research(
///   flow: Workflow(services),
///   researcher: AgentBinding(services, input, output),
///   definition: Definition(input, output),
///   questions: List(input),
///   stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
/// ) -> Result(RequiredGroup(output), Error(AgentError)) {
///   run_required_group(
///     flow,
///     key: "research",
///     agent: researcher,
///     definition:,
///     inputs: questions,
///     stop:,
///   )
/// }
/// ```
pub fn run_required_group(
  flow: Workflow(services),
  key key: String,
  agent binding: AgentBinding(services, input, output),
  definition definition: Definition(input, output),
  inputs values: List(input),
  stop stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  let target = Target(binding, definition)
  use plan <- try(create_plan(
    flow,
    key,
    target,
    index_map(values, create_argument),
  ))
  run_required_plan(
    flow,
    plan,
    repeat(create_branch_reader(target), length(values)),
    stop,
  )
}

/// Send the same typed input to each registered agent. The group uses
/// the parent pin and Assigned stores each child's pin. Check the entire
/// plan before admission and fence failures as for run_required_group.
///
/// ### Send one input to different registered agents <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/drive_agents.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/subagent.{type Parent}
/// import dream_agent/workflow.{
///   type GroupStop, type RequiredGroup, type Workflow, run_required_agents,
/// }
/// import dream_errors.{type Error}
///
/// pub fn drive_agents(
///   flow: Workflow(services),
///   agents: List(
///     #(AgentBinding(services, input, output), Definition(input, output)),
///   ),
///   draft: input,
///   stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
/// ) -> Result(RequiredGroup(output), Error(AgentError)) {
///   run_required_agents(flow, key: "checks", agents:, input: draft, stop:)
/// }
/// ```
pub fn run_required_agents(
  flow: Workflow(services),
  key key: String,
  agents agents: List(
    #(AgentBinding(services, input, output), Definition(input, output)),
  ),
  input value: input,
  stop stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  use #(plan, targets) <- try(create_assignment(flow, key, agents, value, None))
  run_required_plan(flow, plan, map(targets, create_branch_reader), stop)
}

/// Collect private reports from distinct registered agents in assignment order.
/// A recorded child failure is data. Check prior results before dispatching
/// unfinished work. The harness owns the success rule and scheduling policy.
/// Use run_required_agents when one failure must stop all siblings.
///
///
/// ### Recover each assigned outcome <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/check_reports.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/workflow.{type BranchReport, type Workflow, run_agent_reports}
/// import dream_errors.{type Error}
///
/// pub fn check_reports(
///   flow: Workflow(services),
///   agents: List(
///     #(AgentBinding(services, input, output), Definition(input, output)),
///   ),
///   draft: input,
/// ) -> Result(List(BranchReport(output)), Error(AgentError)) {
///   run_agent_reports(flow, key: "checks", agents:, input: draft)
/// }
/// ```
pub fn run_agent_reports(
  flow: Workflow(services),
  key key: String,
  agents agents: List(
    #(AgentBinding(services, input, output), Definition(input, output)),
  ),
  input value: input,
) -> Result(List(BranchReport(output)), Error(AgentError)) {
  use #(plan, targets) <- try(create_assignment(flow, key, agents, value, None))
  use before <- try(load_progress(flow, plan))
  use pending <- try(build_pending(flow, plan, before))
  case pending.jobs {
    [] -> deserialize_reports(before, plan, targets)
    jobs -> {
      use _checked <- try(build_required_result(
        before,
        plan,
        map(targets, create_branch_reader),
      ))
      use joined <- try(run_remaining(flow, plan, before, jobs))
      deserialize_reports(joined, plan, targets)
    }
  }
}

/// Join all branch outcomes while success remains possible. Leave failed
/// reports in the private journal and return successful outputs in order.
/// On recovery or return from scheduling, stop impossible groups under lock.
/// A live scheduler must also fence admissions when a failure commits.
///
///
/// ### Require an explicit success policy <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/partial_agents.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/subagent.{type Parent}
/// import dream_agent/workflow.{
///   type GroupStop, type RequiredGroup, type SuccessPolicy, type Workflow,
///   run_partial_agents,
/// }
/// import dream_errors.{type Error}
///
/// pub fn partial_agents(
///   flow: Workflow(services),
///   agents: List(
///     #(AgentBinding(services, input, output), Definition(input, output)),
///   ),
///   draft: input,
///   policy: SuccessPolicy,
///   stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
/// ) -> Result(RequiredGroup(output), Error(AgentError)) {
///   run_partial_agents(
///     flow,
///     key: "checks",
///     agents:,
///     input: draft,
///     require: policy,
///     stop:,
///   )
/// }
/// ```
pub fn run_partial_agents(
  flow: Workflow(services),
  key key: String,
  agents agents: List(
    #(AgentBinding(services, input, output), Definition(input, output)),
  ),
  input value: input,
  require policy: SuccessPolicy,
  stop stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  use Nil <- try(validate_success(policy, length(agents)))
  use #(plan, targets) <- try(create_assignment(
    flow,
    key,
    agents,
    value,
    Some(policy),
  ))
  run_required_plan(flow, plan, map(targets, create_branch_reader), stop)
}

/// Check whether an assigned group can still succeed without scheduling work.
/// In the trusted runner's save transaction, record the failure, then use a
/// loader and stop writer bound to that same transaction and tree lock.
/// Roll back on any error. Reconcile a lost acknowledgement from the journal.
///
/// ### Check siblings inside the report transaction <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/stop_checks.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/subagent.{type Parent}
/// import dream_agent/workflow.{
///   type AssignmentRule, type GroupStop, type RequiredGroup, type Workflow,
///   stop_failed_agents,
/// }
/// import dream_errors.{type Error}
///
/// pub fn stop_checks(
///   flow: Workflow(services),
///   agents: List(
///     #(AgentBinding(services, input, output), Definition(input, output)),
///   ),
///   draft: input,
///   policy: AssignmentRule,
///   stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
/// ) -> Result(RequiredGroup(output), Error(AgentError)) {
///   stop_failed_agents(
///     flow,
///     key: "checks",
///     agents:,
///     input: draft,
///     require: policy,
///     stop:,
///   )
/// }
/// ```
pub fn stop_failed_agents(
  flow: Workflow(services),
  key key: String,
  agents agents: List(
    #(AgentBinding(services, input, output), Definition(input, output)),
  ),
  input value: input,
  require rule: AssignmentRule,
  stop stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  use policy <- try(get_assignment_policy(rule, length(agents)))
  use #(plan, targets) <- try(create_assignment(
    flow,
    key,
    agents,
    value,
    policy,
  ))
  use states <- try(load_progress(flow, plan))
  use _verified <- try(build_pending(flow, plan, states))
  use status <- try(build_required_result(
    states,
    plan,
    map(targets, create_branch_reader),
  ))
  apply_group_stop(status, flow.parent, plan, stop)
}

/// Build a stage without opening a journal. Count the first verdict as
/// review one. Pin the deterministic acceptance function and count to the
/// parent definition so recovery applies the same policy.
///
/// ### Drive a checked revision stage <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/revision_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{type Branch}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/workflow.{
///   type FeedbackJournal, type Revision, type RevisionResult, type Workflow,
///   create_revision_stage, run_revision_stage,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn review_drafts(
///   flow: Workflow(services),
///   original: Revision(draft),
///   writer: Branch(services, verdict, draft),
///   reviewer: Branch(services, draft, verdict),
///   accepted: fn(verdict) -> Bool,
///   rounds: Int,
///   journal: FeedbackJournal(draft, verdict),
/// ) -> Result(RevisionResult(draft, verdict), Error(AgentError)) {
///   use stage <- try(create_revision_stage(writer, reviewer:, accepted:, rounds:))
///   run_revision_stage(
///     flow,
///     stage,
///     original:,
///     writer_key: "writer",
///     review_key: "review",
///     journal:,
///   )
/// }
/// ```
pub fn create_revision_stage(
  writer: Participant(services, verdict, draft),
  reviewer reviewer: Participant(services, draft, verdict),
  accepted accepted: fn(verdict) -> Bool,
  rounds rounds: Int,
) -> Result(RevisionStage(services, draft, verdict), Error(AgentError)) {
  case rounds > 0 {
    True ->
      Ok(RevisionStage(
        Target(writer.agent, writer.definition),
        Target(reviewer.agent, reviewer.definition),
        accepted,
        rounds,
      ))
    False -> Error(create_error(ConfigInvalid(InvalidReviewCount(rounds))))
  }
}

/// Drive a revision stage from the first authorized draft. Reuse both stage
/// keys on restart. Every read must recheck the exact input, session and
/// authority. Keep the returned history private and check it again on release.
/// A last rejection never submits feedback or starts another writer.
///
/// ### Drive a checked revision stage <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/revision_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/config.{type Branch}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/workflow.{
///   type FeedbackJournal, type Revision, type RevisionResult, type Workflow,
///   create_revision_stage, run_revision_stage,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn review_drafts(
///   flow: Workflow(services),
///   original: Revision(draft),
///   writer: Branch(services, verdict, draft),
///   reviewer: Branch(services, draft, verdict),
///   accepted: fn(verdict) -> Bool,
///   rounds: Int,
///   journal: FeedbackJournal(draft, verdict),
/// ) -> Result(RevisionResult(draft, verdict), Error(AgentError)) {
///   use stage <- try(create_revision_stage(writer, reviewer:, accepted:, rounds:))
///   run_revision_stage(
///     flow,
///     stage,
///     original:,
///     writer_key: "writer",
///     review_key: "review",
///     journal:,
///   )
/// }
/// ```
pub fn run_revision_stage(
  flow: Workflow(services),
  stage: RevisionStage(services, draft, verdict),
  original original: Revision(draft),
  writer_key writer_key: String,
  review_key review_key: String,
  journal journal: FeedbackJournal(draft, verdict),
) -> Result(RevisionResult(draft, verdict), Error(AgentError)) {
  let driver = ReviewDriver(flow, stage, writer_key, review_key, journal)
  use pin <- try(require_target(stage.writer, flow.registry))
  use Nil <- try(validate_review_origin(driver, original.writer, pin))
  run_round(driver, RoundState(1, original, None, []))
}

/// Open or recover a decision only for the last rejection of a checked
/// stage. Supply its original review key. The harness rechecks authority
/// before showing any draft or applying a selection. A feedback request
/// identifies the exact verdict to admit once through the original key.
///
/// ### Recover a private review decision <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_decision.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Matcher}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/workflow.{
///   type ReviewJournal, type ReviewResolution, type RevisionResult,
///   type RevisionStage, type StepResult, type Workflow, run_review_decision,
/// }
/// import dream_errors.{type Error}
///
/// pub fn decide_draft(
///   flow: Workflow(services),
///   stage: RevisionStage(services, draft, verdict),
///   boundary: RevisionResult(draft, verdict),
///   reviewer: Matcher,
///   journal: ReviewJournal(draft, verdict),
/// ) -> Result(StepResult(ReviewResolution(draft, verdict)), Error(AgentError)) {
///   run_review_decision(
///     flow,
///     stage,
///     boundary:,
///     review_key: "review",
///     answered_by: reviewer,
///     journal:,
///   )
/// }
/// ```
pub fn run_review_decision(
  flow: Workflow(services),
  stage: RevisionStage(services, draft, verdict),
  boundary result: RevisionResult(draft, verdict),
  review_key key: String,
  answered_by reviewer: Matcher,
  journal journal: ReviewJournal(draft, verdict),
) -> Result(StepResult(ReviewResolution(draft, verdict)), Error(AgentError)) {
  let run = flow.parent.run
  let last = get_round_key(key, stage.rounds)
  let step = StepKey(run.organization, run.id, run.pin, last <> "/decision")
  use writer <- try(require_target(stage.writer, flow.registry))
  use pin <- try(require_target(stage.reviewer, flow.registry))
  use #(history, final) <- try(require_boundary(
    result,
    stage,
    step,
    writer,
    key,
  ))
  let request = ReviewRequest(step, pin, reviewer, history)
  use snapshot <- try(journal.open_or_load(flow.parent, request))
  use answer <- try(load_review_answer(request, snapshot))
  case answer {
    None -> Ok(StepPaused(WaitingForDecision(snapshot.decision.id)))
    Some(choice) -> apply_review_answer(request, final, choice, stage.rounds)
  }
}

/// Run or recover one named review. Use a distinct journal key per round.
/// The loader verifies the writer, session and draft against the original
/// stage under current permissions. Supply the deterministic acceptance
/// rule from the pinned workflow. No feedback is submitted by this read.
///
/// ### Recover a review in the original writer session <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_round.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/workflow.{
///   type ReviewRound, type Workflow, type Writer, run_review_step,
/// }
/// import dream_errors.{type Error}
///
/// pub fn review_round(
///   flow: Workflow(services),
///   reviewer: AgentBinding(services, draft, verdict),
///   definition: Definition(draft, verdict),
///   writer: Writer,
///   draft: draft,
///   accepted: fn(verdict) -> Bool,
/// ) -> Result(ReviewRound(draft, verdict), Error(AgentError)) {
///   run_review_step(
///     flow,
///     key: "review/round-1",
///     reviewer: reviewer,
///     definition: definition,
///     writer: writer,
///     draft: draft,
///     accepted: accepted,
///   )
/// }
/// ```
pub fn run_review_step(
  flow: Workflow(services),
  key key: String,
  reviewer reviewer: AgentBinding(services, draft, verdict),
  definition definition: Definition(draft, verdict),
  writer writer: Writer,
  draft draft: draft,
  accepted accepted: fn(verdict) -> Bool,
) -> Result(ReviewRound(draft, verdict), Error(AgentError)) {
  let target = Target(reviewer, definition)
  use plan <- try(create_plan(flow, key, target, [#(Reviewing(writer), draft)]))
  use Nil <- try(validate_writer(plan.step, writer))
  use report <- try(run_single_branch(flow, plan, target))
  use verdict <- try(report.result)
  let action = get_review_action(writer, report.child, accepted(verdict))
  Ok(ReviewRound(plan.step, writer, draft, report.child, verdict, action))
}

/// Submit a rejected verdict to the trusted session adapter. An accepted
/// draft returns None without a write. Before committing, the adapter must
/// verify the entire round against the journal, enforce the round policy
/// and recheck authority, ownership and eligibility under lock. Return
/// only the committed receipt. A failed acknowledgement may hide a write.
///
/// ### Admit feedback for a rejected review <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_delivery.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/workflow.{
///   type FeedbackReceipt, type ReviewRound, save_review_feedback,
/// }
/// import dream_errors.{type Error}
/// import gleam/option.{type Option}
///
/// pub fn review_delivery(
///   round: ReviewRound(draft, verdict),
///   commit: fn(ReviewRound(draft, verdict)) ->
///     Result(FeedbackReceipt, Error(AgentError)),
/// ) -> Result(Option(FeedbackReceipt), Error(AgentError)) {
///   save_review_feedback(round, commit)
/// }
/// ```
pub fn save_review_feedback(
  round: ReviewRound(draft, verdict),
  commit: fn(ReviewRound(draft, verdict)) ->
    Result(FeedbackReceipt, Error(AgentError)),
) -> Result(Option(FeedbackReceipt), Error(AgentError)) {
  case round.action {
    DraftAccepted -> Ok(None)
    ReturnFeedback(key) -> save_rejection(round, key, commit)
  }
}

/// Recover progress from one ordered, complete review history under current access.
/// The loader verifies the stage, each draft, verdict and writer input against
/// the pinned journal. This pure check cannot detect omitted journal entries.
/// A missing receipt requires reconciliation before any delivery.
///
/// ### Recover progress without repeating a review <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/review_history.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/workflow.{
///   type ReviewProgress, type ReviewRecord, get_review_progress,
/// }
/// import dream_errors.{type Error}
///
/// pub fn review_history(
///   first: ReviewRecord(draft, verdict),
///   later: List(ReviewRecord(draft, verdict)),
/// ) -> Result(ReviewProgress(draft, verdict), Error(AgentError)) {
///   get_review_progress(first, later)
/// }
/// ```
pub fn get_review_progress(
  first: ReviewRecord(draft, verdict),
  later: List(ReviewRecord(draft, verdict)),
) -> Result(ReviewProgress(draft, verdict), Error(AgentError)) {
  use start <- try(build_review_cursor(first, new(), new()))
  use cursor <- try(try_fold(later, start, get_next_review))
  Ok(cursor.progress)
}

/// Run or recover one writer revision using the verdict as typed input.
/// Only call after checking the complete review history and round policy.
/// Revalidate the exact plan, audience, feedback and authority under lock.
/// The trusted runner must handle Revising through the original session.
/// This step neither submits feedback nor schedules another review.
///
/// ### Recover a writer revision from committed feedback <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/revision_step.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/workflow.{
///   type ReviewRecord, type Revision, type Workflow, run_revision_step,
/// }
/// import dream_errors.{type Error}
///
/// pub fn revision_step(
///   flow: Workflow(services),
///   writer: AgentBinding(services, verdict, draft),
///   definition: Definition(verdict, draft),
///   review: ReviewRecord(draft, verdict),
/// ) -> Result(Revision(draft), Error(AgentError)) {
///   run_revision_step(flow, key: "writer/round-2", writer:, definition:, review:)
/// }
/// ```
pub fn run_revision_step(
  flow: Workflow(services),
  key key: String,
  writer writer: AgentBinding(services, verdict, draft),
  definition definition: Definition(verdict, draft),
  review review: ReviewRecord(draft, verdict),
) -> Result(Revision(draft), Error(AgentError)) {
  let target = Target(writer, definition)
  use receipt <- try(get_revision_receipt(review))
  use plan <- try(
    create_plan(flow, key, target, [#(Revising(receipt), review.round.verdict)]),
  )
  use Nil <- try(validate_revision_plan(plan, receipt))
  use report <- try(run_single_branch(flow, plan, target))
  use draft <- try(report.result)
  Ok(Revision(Writer(..receipt.writer, run: report.child), draft))
}

/// Validate active time, VM work and the interval between work checks.
/// Both durations must be positive exact millisecond waits supported by
/// Erlang. Replies and the deadline can interrupt the wait between checks.
/// A script may consume extra reductions before the next sample.
///
/// ### Check a script budget <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/script_budget.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/workflow.{type ScriptBudget, create_script_budget}
/// import dream_errors.{type Error}
/// import gleam/time/duration.{type Duration}
///
/// pub fn prepare_script(
///   active: Duration,
///   work: Int,
///   sample: Duration,
///   heap: Int,
///   bytes: Int,
/// ) -> Result(ScriptBudget, Error(AgentError)) {
///   create_script_budget(
///     duration: active,
///     reductions: work,
///     interval: sample,
///     heap_words: heap,
///     string_bytes: bytes,
///   )
/// }
/// ```
pub fn create_script_budget(
  duration duration: Duration,
  reductions reductions: Int,
  interval interval: Duration,
  heap_words heap_words: Int,
  string_bytes string_bytes: Int,
) -> Result(ScriptBudget, Error(AgentError)) {
  use active <- try(validate_script_duration(duration))
  use work <- try(validate_script_work(reductions))
  use sample <- try(validate_work_interval(interval))
  use heap <- try(validate_script_heap(heap_words))
  use bytes <- try(validate_string_budget(string_bytes))
  Ok(ScriptBudget(active, work, sample, heap, bytes))
}

/// Execute under the calling task with a fresh workflow state. The optional
/// interpreter runs the decoder against the full list of Lua return values.
/// Only consult evidence after a killed exit. Correlate the exact worker PID.
///
/// ### Decode the Lua return list <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/script_result.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/workflow.{type ScriptBudget, run_script}
/// import dream_errors.{type Error}
/// import gleam/dynamic/decode.{int, list}
/// import gleam/option.{None}
///
/// pub fn read_values(
///   source: String,
///   budget: ScriptBudget,
/// ) -> Result(List(Int), Error(AgentError)) {
///   run_script(source, budget:, decoder: list(int), evidence: None)
/// }
/// ```
pub fn run_script(
  source: String,
  budget budget: ScriptBudget,
  decoder decoder: Decoder(value),
  evidence evidence: Option(fn(Pid) -> ScriptTermination),
) -> Result(value, Error(AgentError)) {
  run_script_worker(
    source,
    budget,
    decode_result(_, decoder),
    evidence,
    None,
    script_failure,
  )
}

/// Bind an allowed helper by value. The registry must match its exact
/// reference, version and codecs. Present only a successfully decoded value.
///
/// ### Bind a typed helper <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/script_helper.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type AgentBinding}
/// import dream_agent/config.{type Definition}
/// import dream_agent/workflow.{type ScriptHelper, create_script_helper}
/// import gleam/int.{to_string}
///
/// pub fn count_helper(
///   agent: AgentBinding(services, String, Int),
///   definition: Definition(String, Int),
/// ) -> ScriptHelper(services) {
///   create_script_helper(agent, definition:, present: to_string)
/// }
/// ```
pub fn create_script_helper(
  agent: AgentBinding(services, String, output),
  definition definition: Definition(String, output),
  present present: fn(output) -> String,
) -> ScriptHelper(services) {
  let target = Target(agent, definition)
  ScriptHelper(require_target(target, _), get_script_text(
    _,
    agent,
    definition,
    present,
  ))
}

/// Run a script under a stable key. Journal each call at its one-based
/// position. Resolve the whole group before submitting any child.
/// Journal time as a timestamp and give Lua its UTC RFC 3339 text.
///
/// ### Read a journaled report <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/script_journal.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/workflow.{
///   type ScriptBudget, type ScriptJournal, run_script_with_journal,
/// }
/// import dream_errors.{type Error}
/// import gleam/dynamic/decode.{list, string}
/// import gleam/option.{None}
///
/// pub fn read_report(
///   source: String,
///   journal: ScriptJournal(services),
///   budget: ScriptBudget,
/// ) -> Result(List(String), Error(AgentError)) {
///   run_script_with_journal(
///     source,
///     key: "report",
///     journal:,
///     budget:,
///     decoder: list(string),
///     evidence: None,
///   )
/// }
/// ```
pub fn run_script_with_journal(
  source: String,
  key key: String,
  journal journal: ScriptJournal(services),
  budget budget: ScriptBudget,
  decoder decoder: Decoder(value),
  evidence evidence: Option(fn(Pid) -> ScriptTermination),
) -> Result(value, Error(AgentError)) {
  let journal = create_script_host(journal)
  let host = fn(position, request, reply) {
    run_script_position(key, position, request, reply, journal)
  }
  run_script_worker(
    source,
    budget,
    decode_result(_, decoder),
    evidence,
    Some(host),
    script_failure,
  )
}

/// Check a committed prefix against the current parent, exact script and
/// registered child definitions. Load all committed calls under current
/// authority. Return an error for missing history instead of fabricating an
/// empty prefix. The existing journal handles the first unfinished call.
///
/// ### Rebuild a report <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/replay_script.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/subagent.{type Parent}
/// import dream_agent/workflow.{
///   type ScriptBudget, type ScriptDefinition, type ScriptHistory,
///   type ScriptJournal, type StepKey, run_script_replay,
/// }
/// import dream_errors.{type Error}
/// import gleam/dynamic/decode.{list, string}
/// import gleam/option.{None}
///
/// pub fn resume_report(
///   definition: ScriptDefinition,
///   load: fn(Parent, StepKey) -> Result(ScriptHistory, Error(AgentError)),
///   journal: ScriptJournal(services),
///   budget: ScriptBudget,
/// ) -> Result(List(String), Error(AgentError)) {
///   run_script_replay(
///     definition,
///     key: "report",
///     load:,
///     journal:,
///     budget:,
///     decoder: list(string),
///     evidence: None,
///   )
/// }
/// ```
pub fn run_script_replay(
  definition: ScriptDefinition,
  key key: String,
  load load: fn(Parent, StepKey) -> Result(ScriptHistory, Error(AgentError)),
  journal journal: ScriptJournal(services),
  budget budget: ScriptBudget,
  decoder decoder: Decoder(value),
  evidence evidence: Option(fn(Pid) -> ScriptTermination),
) -> Result(value, Error(AgentError)) {
  let journal = create_script_host(journal)
  let step = get_script_pin(key, journal)
  use history <- try(load(journal.steps.parent, step))
  use Nil <- try(require_observation(
    step,
    create_named_binding(step),
    history.access,
  ))
  use entries <- try(validate_script_history(definition, key, history, journal))
  let host = fn(position, request, mailbox) {
    get_script_call(key, position, request, mailbox, journal, entries)
  }
  use result <- try(run_script_worker(
    definition.source,
    budget,
    validate_script_return(_, size(entries), decoder),
    evidence,
    Some(host),
    script_failure,
  ))
  result
}

fn get_script_text(stored, agent, definition, present) {
  use value <- try(deserialize_output(stored, agent, definition:))
  Ok(present(value))
}

fn route_script_results(dispatch, helpers, reply, results) {
  reply(get_script_results(get_script_assignments(dispatch), helpers, results))
}

fn get_script_results(children, helpers, results) {
  use bodies <- try(results |> map_error(script_job_failure))
  use pairs <- try(
    strict_zip(children, bodies) |> map_error(script_job_failure),
  )
  try_map(pairs, get_script_output(_, helpers))
}

fn script_job_failure(_reason: Nil) {
  script_failure(ScriptHostFailed)
}

fn get_script_assignments(dispatch) {
  case dispatch {
    AssignOne(child) -> [child]
    AssignGroup(children) -> children
  }
}

fn create_script_host(journal: ScriptJournal(services)) {
  let helpers =
    map_values(journal.helpers, fn(_, helper) {
      create_script_target(helper, journal.registry)
    })
  ScriptHost(journal.steps, helpers, journal.start)
}

fn create_script_target(helper: ScriptHelper(services), registry) {
  ScriptTarget(helper.resolve(registry), helper.read)
}

fn get_script_output(
  pair: #(ScriptAssignment, StoredOutput),
  helpers: Dict(String, ScriptTarget),
) {
  let #(child, body) = pair
  use helper <- try(get(helpers, child.alias) |> map_error(script_job_failure))
  helper.read(body)
}

fn get_saved_outputs(children, helpers, values) {
  case get_script_results(children, helpers, Ok(values)) {
    Ok(outputs) -> Ok(ScriptOutputs(outputs))
    Error(reason) -> Ok(JournalProblem(reason))
  }
}

@external(erlang, "dream_agent_script_ffi", "count_calls")
fn count_script_calls() -> Int

fn validate_script_return(data, expected, decoder) {
  let calls = count_script_calls()
  case calls < expected {
    True -> Ok(Error(script_failure(ScriptDiverged(calls + 1))))
    False -> gleam_result_map(decode_result(data, decoder), Ok)
  }
}

fn get_script_pin(key: String, journal: ScriptHost) {
  let run = journal.steps.parent.run
  StepKey(run.organization, run.id, run.pin, key)
}

fn validate_script_history(
  definition: ScriptDefinition,
  key,
  history: ScriptHistory,
  journal,
) {
  use saved <- try(get_script_content(history.step, history.definition))
  case #(history.step, saved) == #(get_script_pin(key, journal), definition) {
    True -> Ok(index_map(history.calls, create_script_slot) |> from_list)
    False -> Error(script_failure(ScriptIdentityChanged))
  }
}

fn create_script_slot(record, index) {
  #(index + 1, record)
}

fn get_script_call(key, position, request, mailbox, journal, history) {
  case get(history, position) {
    Error(Nil) -> run_script_position(key, position, request, mailbox, journal)
    Ok(record) -> get_script_record(key, position, request, record, journal)
  }
}

fn get_script_record(key, position, request, record: ScriptRecord, journal) {
  let name = key <> "/lua/" <> int_to_string(position)
  case record.step == get_script_pin(name, journal) {
    False -> Error(ScriptDiverged(position))
    True -> load_script_answer(request, record, position, journal)
  }
}

fn get_script_content(step: StepKey, body: Content(value)) {
  case body {
    Available(value) -> Ok(value)
    Removed -> Error(workflow_error(step, WorkflowResultMissing(step.key)))
  }
}

fn load_script_answer(request, record: ScriptRecord, position, journal) {
  case require_script_fact(record) {
    Ok(fact) -> get_script_answer(request, fact, position, journal)
    Error(reason) -> Ok(JournalProblem(reason))
  }
}

fn require_script_fact(record: ScriptRecord) {
  let step = record.step
  use Nil <- try(require_observation(
    step,
    create_named_binding(step),
    record.access,
  ))
  get_script_content(step, record.fact)
}

fn get_script_answer(request, fact, position, journal) {
  case request, fact {
    ScriptTime, ScriptClock(at) -> Ok(ScriptValue(to_rfc3339(at, utc_offset)))
    ScriptNote(text), ScriptLog(saved) if text == saved -> Ok(ScriptRecorded)
    ScriptSingle(item), ScriptChildren(AssignOne(saved), [value]) ->
      get_script_children([item], [saved], [value], position, journal)
    ScriptGroup(items), ScriptChildren(AssignGroup(saved), values) ->
      get_script_children(items, saved, values, position, journal)
    _, _ -> Error(ScriptDiverged(position))
  }
}

fn get_script_children(items, saved, values, position, journal) {
  let children = try_map(items, get_script_target(_, journal))
  case #(children, length(values)) == #(Ok(saved), length(saved)) {
    True -> get_saved_outputs(saved, journal.helpers, values)
    False -> Error(ScriptDiverged(position))
  }
}

@external(erlang, "dream_agent_script_ffi", "reply")
fn route_script_reply(
  mailbox: ScriptMailbox,
  value: Result(List(String), Error(AgentError)),
) -> Nil

fn script_failure(problem: ScriptError) {
  create_error(WorkflowFailed(ScriptFailed(problem)))
}

fn run_script_position(key, position, request, mailbox, journal) {
  let name = key <> "/lua/" <> int_to_string(position)
  run_script_call(name, request, route_script_reply(mailbox, _), journal)
}

fn run_script_call(
  key: String,
  request: ScriptRequest,
  reply: fn(Result(List(String), Error(AgentError))) -> Nil,
  journal: ScriptHost,
) -> Result(ScriptReply, ScriptError) {
  case request {
    ScriptTime -> load_script_time(key, journal.steps)
    ScriptNote(text) -> save_script_note(key, text, journal.steps)
    ScriptSingle(pair) -> start_script_assignment(key, pair, reply, journal)
    ScriptGroup(pairs) -> start_script_group(key, pairs, reply, journal)
  }
}

fn start_script_assignment(key, pair, reply, journal) {
  use child <- try(get_script_target(pair, journal))
  start_script_job(key, AssignOne(child), reply, journal)
}

fn start_script_group(key, pairs, reply, journal) {
  use group <- try(try_map(pairs, get_script_target(_, journal)))
  start_script_job(key, AssignGroup(group), reply, journal)
}

fn get_script_target(pair: #(String, String), journal: ScriptHost) {
  let #(alias, message) = pair
  use helper <- try(
    get(journal.helpers, alias) |> map_error(fn(_) { AgentNotAllowed(alias) }),
  )
  use pin <- try(
    helper.pin
    |> map_error(fn(_) { AgentNotAllowed(alias) }),
  )
  Ok(ScriptAssignment(alias, pin, message))
}

fn start_script_job(
  key: String,
  dispatch: ScriptDispatch,
  reply: fn(Result(List(String), Error(AgentError))) -> Nil,
  journal: ScriptHost,
) {
  let parent = journal.steps.parent
  let run = parent.run
  let step = StepKey(run.organization, run.id, run.pin, key)
  let receive_results = fn(results) {
    route_script_results(dispatch, journal.helpers, reply, results)
  }
  case journal.start(parent, step, dispatch, receive_results) {
    Ok(job) -> Ok(ScriptJob(job))
    Error(Nil) -> Error(ScriptHostFailed)
  }
}

fn load_script_time(key: String, steps: StepJournal) {
  case load_fact(build_operation(steps.parent, key, ReadTime), steps) {
    Ok(#(ObservedTime(at), _)) -> Ok(ScriptValue(to_rfc3339(at, utc_offset)))
    Ok(_) -> Error(ScriptHostFailed)
    Error(reason) -> Ok(JournalProblem(reason))
  }
}

fn save_script_note(key: String, text: String, steps: StepJournal) {
  case load_fact(build_operation(steps.parent, key, RecordNote(text)), steps) {
    Ok(#(NoteRecorded, _)) -> Ok(ScriptRecorded)
    Ok(_) -> Error(ScriptHostFailed)
    Error(reason) -> Ok(JournalProblem(reason))
  }
}

// Erlang receive accepts unsigned 32-bit millisecond waits.
const maximum_wait = 4_294_967_295

@external(erlang, "dream_agent_script_ffi", "execute")
fn run_script_worker(
  source: String,
  budget: ScriptBudget,
  decoder: fn(Dynamic) -> Result(value, List(DecodeError)),
  evidence: Option(fn(Pid) -> ScriptTermination),
  host: Option(
    fn(Int, ScriptRequest, ScriptMailbox) -> Result(ScriptReply, ScriptError),
  ),
  failure: fn(ScriptError) -> Error(AgentError),
) -> Result(value, Error(AgentError))

fn validate_string_budget(bytes: Int) {
  case bytes > 0 {
    True -> Ok(bytes)
    False -> Error(create_error(ConfigInvalid(InvalidStringBudget(bytes))))
  }
}

fn validate_script_duration(duration: Duration) {
  case get_exact_wait(duration) {
    Some(value) -> Ok(value)
    None -> Error(create_error(ConfigInvalid(InvalidScriptDuration(duration))))
  }
}

fn validate_work_interval(interval: Duration) {
  case get_exact_wait(interval) {
    Some(value) -> Ok(value)
    None -> Error(create_error(ConfigInvalid(InvalidWorkInterval(interval))))
  }
}

fn get_exact_wait(duration: Duration) -> Option(Int) {
  let #(seconds, nanos) = to_seconds_and_nanoseconds(duration)
  let total = seconds * 1_000_000_000 + nanos
  let milliseconds = total / 1_000_000
  validate_wait(milliseconds, total % 1_000_000)
}

fn validate_wait(milliseconds: Int, remainder: Int) {
  case remainder {
    0 if milliseconds > 0 && milliseconds <= maximum_wait -> Some(milliseconds)
    _ -> None
  }
}

@external(erlang, "dream_agent_script_ffi", "get_minimum_heap")
fn get_minimum_heap() -> Int

fn validate_script_heap(words: Int) {
  case words >= get_minimum_heap() {
    True -> Ok(words)
    False -> Error(create_error(ConfigInvalid(InvalidScriptHeap(words))))
  }
}

fn validate_script_work(reductions: Int) {
  case reductions > 0 {
    True -> Ok(reductions)
    False -> Error(create_error(ConfigInvalid(InvalidScriptWork(reductions))))
  }
}

fn apply_stage_join(
  stage: ParallelPlan(services, output),
  joined: RequiredGroup(#(Int, String)),
) -> Result(State(services, output), Error(AgentError)) {
  case joined {
    RequiredComplete(parts) -> stage.advance(parts)
    RequiredFailed([#(_, reason), ..], _) -> Error(reason)
    _ ->
      Error(workflow_error(
        stage.plan.step,
        WorkflowIncomplete(stage.plan.step.key),
      ))
  }
}

fn create_stage_branch(
  pair: #(AgentBinding(services, input, output), Definition(input, output)),
) -> StageBranch(input, output) {
  StageBranch(create_stage_target(pair.0, pair.1), pair.1)
}

fn get_target(branch: StageBranch(input, output)) -> StageTarget {
  branch.target
}

fn create_slot(
  branch: StageBranch(input, output),
  index: Int,
) -> #(Int, Definition(input, output)) {
  #(index, branch.definition)
}

fn require_scalar() -> Result(List(#(String, output)), Error(AgentError)) {
  Error(create_error(ConfigInvalid(ExpectedRouteChoices)))
}

fn create_requirement(policy: Option(SuccessPolicy)) -> Requirement {
  case policy {
    None -> Every
    Some(AtLeast(count)) -> Minimum(count)
    Some(BestEffort) -> AnyOutcome
  }
}

fn get_rule(rule: Requirement) -> AssignmentRule {
  case rule {
    Every -> AllRequired
    Minimum(count) -> PartialSuccess(AtLeast(count))
    AnyOutcome -> PartialSuccess(BestEffort)
  }
}

fn build_batch(
  value: input,
  branches: List(StageBranch(input, output)),
  rule: Requirement,
) {
  Scatter(Batch(
    rule,
    map(branches, create_stage_argument(_, value)),
    ByPosition,
  ))
}

fn require_positional(order: JoinOrder) -> Result(Nil, Error(AgentError)) {
  case order {
    ByPosition -> Ok(Nil)
    ByCommit(_) -> Error(create_error(InvalidStepReply(WrongStep)))
  }
}

fn run_voters(
  stage: ParallelPlan(services, output),
  flow: Workflow(services),
  load_order: VoteOrder,
  before: VoteRead,
) -> Result(State(services, output), Error(AgentError)) {
  use Nil <- try(run_workers(flow, before.pending.jobs))
  use after <- try(load_votes(stage, flow, load_order))
  let step = stage.plan.step
  use Nil <- try(validate_vote_history(before, after, step))
  case after.decided {
    True -> stage.advance(after.parts)
    False -> Error(workflow_error(step, WorkflowIncomplete(step.key)))
  }
}

fn validate_vote_history(
  before: VoteRead,
  after: VoteRead,
  step: StepKey,
) -> Result(Nil, Error(AgentError)) {
  use pairs <- try(
    strict_zip(before.states, after.states) |> map_error(invalid_group(_, step)),
  )
  use _valid <- try(try_fold(pairs, step, validate_transition))
  case take(after.order, length(before.order)) == before.order {
    True -> Ok(Nil)
    False -> Error(workflow_error(step, WorkflowChanged(step.key)))
  }
}

fn load_votes(
  stage: ParallelPlan(services, output),
  flow: Workflow(services),
  load_order: VoteOrder,
) -> Result(VoteRead, Error(AgentError)) {
  case stage.order {
    ByPosition -> Error(create_error(InvalidStepReply(WrongStep)))
    ByCommit(check) -> load_ballots(stage, flow, load_order, check)
  }
}

fn load_ballots(
  stage: ParallelPlan(services, output),
  flow: Workflow(services),
  load_order: VoteOrder,
  check: fn(List(#(Int, String))) -> Result(Bool, Error(AgentError)),
) -> Result(VoteRead, Error(AgentError)) {
  use states <- try(load_progress(flow, stage.plan))
  use pending <- try(build_pending(flow, stage.plan, states))
  use order <- try(load_order(flow.parent, stage.plan))
  use parts <- try(get_ballot_parts(stage, states, order))
  use decided <- try(check(parts))
  Ok(VoteRead(states, order, parts, pending, decided))
}

fn get_ballot_parts(
  stage: ParallelPlan(services, output),
  states: List(Progress),
  order: List(RunId),
) -> Result(List(#(Int, String)), Error(AgentError)) {
  let step = stage.plan.step
  use pairs <- try(
    strict_zip(states, stage.readers) |> map_error(invalid_group(_, step)),
  )
  let entries = from_list(filter_map(pairs, find_ballot))
  use #(remaining, parts) <- try(
    try_fold(order, #(entries, []), fn(cursor, id) {
      add_recorded_ballot(cursor, id, step)
    }),
  )
  case size(remaining) {
    0 -> Ok(reverse(parts))
    _ -> Error(workflow_error(step, WorkflowChanged(step.key)))
  }
}

fn find_ballot(pair: BallotEntry) -> Result(#(RunId, BallotEntry), Nil) {
  case pair.0 {
    Recorded(id, _) -> Ok(#(id, pair))
    _ -> Error(Nil)
  }
}

fn add_recorded_ballot(
  cursor: BallotCursor,
  id: RunId,
  step: StepKey,
) -> Result(BallotCursor, Error(AgentError)) {
  use #(state, reader) <- try(
    get(cursor.0, id) |> map_error(invalid_group(_, step)),
  )
  use report <- try(reader.read(state, step))
  use part <- try(report.result)
  Ok(#(delete(cursor.0, id), [part, ..cursor.1]))
}

fn build_vote_batch(
  value: input,
  branches: List(StageBranch(input, Ballot(choice, reason))),
  election: Election(input, choice, reason),
) {
  // The managed driver can check for a veto before dispatching more voters.
  let order = ByCommit(fn(parts) { get_vote_status(parts, election) })
  Scatter(Batch(Every, map(branches, create_stage_argument(_, value)), order))
}

fn get_vote_status(
  parts: List(#(Int, String)),
  election: Election(input, choice, reason),
) -> Result(Bool, Error(AgentError)) {
  use result <- try(count_ballots(parts, election))
  Ok(result != None)
}

fn parse_vote(
  receipt: Receipt,
  election: Election(input, choice, reason),
) -> Result(choice, Error(AgentError)) {
  use result <- try(count_ballots(receipt.parts, election))
  case result {
    Some(choice) -> Ok(choice)
    None -> Error(invalid_voter(Nil))
  }
}

fn count_ballots(
  parts: List(#(Int, String)),
  election: Election(input, choice, reason),
) -> Result(Option(choice), Error(AgentError)) {
  use votes <- try(
    try_fold(parts, Counting(dict.new()), fn(count, part) {
      add_ballot(count, part, election)
    }),
  )
  case votes {
    Decided(winner) -> Ok(Some(winner))
    Counting(totals) -> Ok(get_winner(totals, length(parts), election))
  }
}

fn add_ballot(
  count: Count(choice),
  part: #(Int, String),
  election: Election(input, choice, reason),
) -> Result(Count(choice), Error(AgentError)) {
  // Both drivers have already checked slot membership. Keep decoding late
  // evidence under the original definition even after a decision.
  use definition <- try(
    get(election.voters, part.0) |> map_error(invalid_voter),
  )
  use ballot <- try(parse_output(part.1, definition.output))
  Ok(add_choice(count, ballot.choice, election.veto))
}

fn invalid_voter(_reason: Nil) -> Error(AgentError) {
  create_error(InvalidStepReply(IncompatibleAnswer))
}

fn add_choice(
  count: Count(choice),
  choice: choice,
  veto: Set(choice),
) -> Count(choice) {
  case count, contains(veto, choice) {
    Decided(_), _ -> count
    _, True -> Decided(choice)
    Counting(totals), False -> Counting(upsert(totals, choice, count_choice))
  }
}

fn count_choice(previous: Option(Int)) -> Int {
  case previous {
    None -> 1
    Some(total) -> total + 1
  }
}

fn get_winner(
  totals: Dict(choice, Int),
  finished: Int,
  election: Election(input, choice, reason),
) -> Option(choice) {
  case finished == size(election.voters) {
    False -> None
    True -> {
      let start = Leader(0, election.tie)
      let winner =
        fold(totals, start, fn(lead, choice, total) {
          get_leader(lead, choice, total, election.tie)
        })
      Some(winner.choice)
    }
  }
}

fn get_leader(
  lead: Leader(choice),
  choice: choice,
  total: Int,
  tie: choice,
) -> Leader(choice) {
  case total {
    n if n > lead.count -> Leader(total, choice)
    n if n == lead.count -> Leader(total, tie)
    _ -> lead
  }
}

fn build_mapped_batch(values: List(item), branch: StageBranch(item, output)) {
  Scatter(Batch(
    Every,
    map(values, create_stage_argument(branch, _)),
    ByPosition,
  ))
}

fn parse_mapped_outputs(
  receipt: Receipt,
  definition: Definition(item, output),
) -> Result(List(output), Error(AgentError)) {
  // Both drivers validate each position and collect required parts in order.
  try_map(receipt.parts, parse_mapped_output(_, definition))
}

fn parse_mapped_output(
  part: #(Int, String),
  definition: Definition(item, output),
) -> Result(output, Error(AgentError)) {
  parse_output(part.1, definition.output)
}

fn create_stage_argument(
  branch: StageBranch(input, output),
  value: input,
) -> Branch {
  let selected = Selected(branch.target, branch.definition.input.encode(value))
  // The journal must validate each available body even while other branches are pending.
  Branch(selected, fn(body) { validate_body(body, branch.definition) })
}

fn validate_body(
  body: String,
  definition: Definition(input, output),
) -> Result(Nil, Error(AgentError)) {
  use _decoded <- try(parse_output(body, definition.output))
  Ok(Nil)
}

fn parse_join(
  receipt: Receipt,
  definitions: List(#(Int, Definition(input, output))),
) -> Result(List(output), Error(AgentError)) {
  // Both paths have already checked every position. Only successes have a body.
  let bodies = from_list(receipt.parts)
  use values <- try(
    try_fold(definitions, [], fn(values, slot) {
      parse_slot(values, slot, bodies)
    }),
  )
  Ok(reverse(values))
}

fn parse_slot(
  values: List(output),
  slot: #(Int, Definition(input, output)),
  bodies: Dict(Int, String),
) -> Result(List(output), Error(AgentError)) {
  case get(bodies, slot.0) {
    Error(Nil) -> Ok(values)
    Ok(body) -> {
      use value <- try(parse_output(body, slot.1.output))
      Ok([value, ..values])
    }
  }
}

fn serialize_stage_input(branch: Branch) -> StoredInput {
  let child = branch.selected.target
  StoredInput(Pin(child.agent, child.version), to_string(branch.selected.input))
}

fn create_parallel_plan(
  state: State(services, output),
  flow: Workflow(services),
) -> Result(ParallelPlan(services, output), Error(AgentError)) {
  use #(parent, execution, work, advance) <- try(get_managed_batch(state))
  let #(key, batch) = get_batch(work)
  let run = flow.parent.run
  let step = StepKey(run.organization, run.id, run.pin, key)
  use Nil <- try(require_execution(step, execution))
  use Nil <- try(require_contract(run.pin, flow.registry, parent))
  use _checked <- try(try_map(batch.branches, require_branch(_, flow.registry)))
  use policy <- try(get_assignment_policy(
    get_rule(batch.rule),
    length(batch.branches),
  ))
  let inputs =
    index_map(batch.branches, fn(branch, index) {
      create_stage_slot(branch, index, policy)
    })
  let readers = index_map(batch.branches, create_stage_reader)
  Ok(ParallelPlan(batch.order, Plan(step, run.pin, inputs), readers, advance))
}

fn require_branch(
  branch: Branch,
  registry: Registry(services),
) -> Result(Nil, Error(AgentError)) {
  let child = branch.selected.target
  require_contract(Pin(child.agent, child.version), registry, child.contract)
}

fn create_stage_slot(
  branch: Branch,
  index: Int,
  policy: Option(SuccessPolicy),
) -> #(Position, String) {
  let input = serialize_stage_input(branch)
  #(create_position(input.pin, index, policy), input.body)
}

fn create_stage_reader(
  branch: Branch,
  index: Int,
) -> BranchReader(#(Int, String)) {
  // Preserve slot identity when failed positions are missing from a partial join.
  BranchReader(fn(progress, step) {
    deserialize_stage_branch(progress, step, branch, index)
  })
}

fn deserialize_stage_branch(
  progress: Progress,
  step: StepKey,
  branch: Branch,
  index: Int,
) -> Result(BranchReport(#(Int, String)), Error(AgentError)) {
  use id, stored <- apply_branch_reader(progress, step)
  deserialize_stage_success(id, stored, branch, index)
}

fn deserialize_stage_success(
  id: RunId,
  stored: StoredOutput,
  branch: Branch,
  index: Int,
) -> Result(BranchReport(#(Int, String)), Error(AgentError)) {
  let child = branch.selected.target
  case stored.pin == Pin(child.agent, child.version) {
    False -> Error(create_error(DefinitionUnavailable))
    True -> {
      use Nil <- try(branch.validate(stored.body))
      Ok(BranchReport(id, Ok(#(index, stored.body))))
    }
  }
}

fn get_assignment_policy(
  rule: AssignmentRule,
  size: Int,
) -> Result(Option(SuccessPolicy), Error(AgentError)) {
  case rule {
    AllRequired -> Ok(None)
    PartialSuccess(policy) -> {
      use Nil <- try(validate_success(policy, size))
      Ok(Some(policy))
    }
  }
}

fn validate_success(
  policy: SuccessPolicy,
  size: Int,
) -> Result(Nil, Error(AgentError)) {
  case policy {
    AtLeast(count) if count <= 0 || count > size ->
      Error(create_error(ConfigInvalid(InvalidSuccessCount(count, size))))
    _ -> Ok(Nil)
  }
}

fn create_assignment(
  flow: Workflow(services),
  key: String,
  agents: List(
    #(AgentBinding(services, input, output), Definition(input, output)),
  ),
  value: input,
  policy: Option(SuccessPolicy),
) -> Result(#(Plan, List(Target(services, input, output))), Error(AgentError)) {
  let run = flow.parent.run
  let step = StepKey(run.organization, run.id, run.pin, key)
  let targets = map(agents, create_target)
  use pins <- try(try_map(targets, require_target(_, flow.registry)))
  use branches <- try(
    strict_zip(
      index_map(pins, fn(pin, index) { create_position(pin, index, policy) }),
      targets,
    )
    |> map_error(invalid_group(_, step)),
  )
  let plan = Plan(step, run.pin, map(branches, serialize_branch(_, value)))
  Ok(#(plan, targets))
}

fn deserialize_reports(
  states: List(Progress),
  plan: Plan,
  targets: List(Target(services, input, output)),
) -> Result(List(BranchReport(output)), Error(AgentError)) {
  use pairs <- try(
    strict_zip(states, targets) |> map_error(invalid_group(_, plan.step)),
  )
  try_map(pairs, deserialize_assigned(_, plan.step))
}

fn deserialize_assigned(
  pair: #(Progress, Target(services, input, output)),
  step: StepKey,
) -> Result(BranchReport(output), Error(AgentError)) {
  deserialize_branch(pair.0, step, pair.1)
}

fn create_target(
  pair: #(AgentBinding(services, input, output), Definition(input, output)),
) -> Target(services, input, output) {
  Target(pair.0, pair.1)
}

fn require_target(
  target: Target(services, input, output),
  registry: Registry(services),
) -> Result(Pin, Error(AgentError)) {
  let child = Pin(get_agent_ref(target.binding), target.definition.version)
  use Nil <- try(require_definition(
    child,
    registry,
    of: target.binding,
    definition: target.definition,
  ))
  Ok(child)
}

fn create_position(
  pin: Pin,
  index: Int,
  policy: Option(SuccessPolicy),
) -> Position {
  case policy {
    None -> Assigned(index, pin)
    Some(rule) -> Partial(index, pin, rule)
  }
}

fn serialize_branch(
  branch: #(Position, Target(services, input, output)),
  value: input,
) -> #(Position, String) {
  serialize_argument(#(branch.0, value), branch.1)
}

fn create_branch_reader(
  target: Target(services, input, output),
) -> BranchReader(output) {
  // The workflow stores this callback across scheduling and reload so each
  // slot uses the same registered decoder before and after child work.
  BranchReader(fn(progress, step) { deserialize_branch(progress, step, target) })
}

fn run_required_plan(
  flow: Workflow(services),
  plan: Plan,
  readers: List(BranchReader(output)),
  stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  use before <- try(load_progress(flow, plan))
  use pending <- try(build_pending(flow, plan, before))
  use status <- try(build_required_result(before, plan, readers))
  use joined <- try(run_required_jobs(
    status,
    flow,
    plan,
    readers,
    before,
    pending,
  ))
  apply_group_stop(joined, flow.parent, plan, stop)
}

fn load_required_result(
  flow: Workflow(services),
  plan: Plan,
  target: Target(services, input, output),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  use states <- try(load_progress(flow, plan))
  use _validated <- try(build_pending(flow, plan, states))
  build_required_result(
    states,
    plan,
    repeat(create_branch_reader(target), length(states)),
  )
}

fn run_required_jobs(
  status: RequiredGroup(output),
  flow: Workflow(services),
  plan: Plan,
  readers: List(BranchReader(output)),
  before: List(Progress),
  pending: Pending,
) -> Result(RequiredGroup(output), Error(AgentError)) {
  case status {
    RequiredPending -> {
      use after <- try(run_remaining(flow, plan, before, pending.jobs))
      build_required_result(after, plan, readers)
    }
    _ -> Ok(status)
  }
}

fn build_required_result(
  states: List(Progress),
  plan: Plan,
  readers: List(BranchReader(output)),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  let initial = RequiredState(plan.step, [], [], [], False)
  use branches <- try(
    strict_zip(states, readers) |> map_error(invalid_group(_, plan.step)),
  )
  use state <- try(try_fold(branches, initial, add_required))
  Ok(get_required_result(state, plan.inputs))
}

fn apply_group_stop(
  status: RequiredGroup(output),
  parent: Parent,
  plan: Plan,
  stop: fn(Parent, GroupStop) -> Result(Nil, Error(AgentError)),
) -> Result(RequiredGroup(output), Error(AgentError)) {
  case status {
    RequiredFailed(failures, cancel) -> {
      let request = GroupStop(plan, map(failures, get_failed_child), cancel)
      use Nil <- try(stop(parent, request))
      Ok(status)
    }
    _ -> Ok(status)
  }
}

fn get_failed_child(failure: #(RunId, Error(AgentError))) -> RunId {
  failure.0
}

fn add_required(
  state: RequiredState(output),
  branch: #(Progress, BranchReader(output)),
) -> Result(RequiredState(output), Error(AgentError)) {
  case branch.0 {
    Unstarted -> Ok(RequiredState(..state, pending: True))
    Started(child) ->
      Ok(
        RequiredState(..state, pending: True, running: [child, ..state.running]),
      )
    Recorded(..) -> add_recorded_branch(state, branch.0, branch.1)
  }
}

fn add_recorded_branch(
  state: RequiredState(output),
  progress: Progress,
  reader: BranchReader(output),
) -> Result(RequiredState(output), Error(AgentError)) {
  use report <- try(reader.read(progress, state.step))
  Ok(add_required_report(state, report))
}

fn add_required_report(
  state: RequiredState(output),
  report: BranchReport(output),
) -> RequiredState(output) {
  case report.result {
    Ok(value) -> RequiredState(..state, outputs: [value, ..state.outputs])
    Error(cause) ->
      RequiredState(..state, failures: [
        #(report.child, cause),
        ..state.failures
      ])
  }
}

fn get_required_result(
  state: RequiredState(output),
  inputs: List(#(Position, String)),
) -> RequiredGroup(output) {
  case is_unreachable(inputs, state.failures), state.pending {
    True, _ -> RequiredFailed(reverse(state.failures), reverse(state.running))
    False, True -> RequiredPending
    False, False -> RequiredComplete(reverse(state.outputs))
  }
}

// The plan builder places the same policy in every partial slot. The
// authorized load compares the entire plan before its results reach here.
fn is_unreachable(
  inputs: List(#(Position, String)),
  failures: List(#(RunId, Error(AgentError))),
) -> Bool {
  case inputs {
    [#(Partial(_, _, BestEffort), _), ..] -> False
    [#(Partial(_, _, AtLeast(count)), _), ..] ->
      length(inputs) - length(failures) < count
    _ -> failures != []
  }
}

fn create_stage_position(routing: Routing, key: String) -> Position {
  case routing {
    Destination(agent, version) -> Routed(Pin(agent, version), key <> "/choice")
    _ -> Stage
  }
}

fn is_positional(position: Position) -> Bool {
  case position {
    Stage | Routed(..) -> True
    Single
    | Parallel(_)
    | Assigned(..)
    | Partial(..)
    | Reviewing(_)
    | Revising(_) -> False
  }
}

fn require_execution(
  step: StepKey,
  reference: String,
) -> Result(Nil, Error(AgentError)) {
  let RunId(id) = step.run
  case reference == uuid_to_string(id) {
    True -> Ok(Nil)
    False -> Error(workflow_error(step, WorkflowChanged(step.key)))
  }
}

fn is_stage(plan: Plan) -> Bool {
  case plan.inputs {
    [#(position, _)] -> is_positional(position)
    _ -> False
  }
}

fn get_group_key(step: StepKey, stage: Bool) -> String {
  preprocessed_array([step_to_json(step, stage)]) |> to_string
}

fn create_named_binding(key: StepKey) -> Binding {
  WorkflowInvocation(key.workflow.agent, key.workflow.version, key.key)
}

fn build_operation(
  parent: Parent,
  key: String,
  operation: StepOperation,
) -> StepPlan {
  let run = parent.run
  StepPlan(StepKey(run.organization, run.id, run.pin, key), operation)
}

fn validate_request(
  operation: StepOperation,
) -> Result(Nil, Error(AgentError)) {
  case operation {
    QuestionFor(question, reviewer) -> validate_question(question, reviewer)
    _ -> Ok(Nil)
  }
}

fn validate_question(
  question: Question,
  reviewer: Matcher,
) -> Result(Nil, Error(AgentError)) {
  use _ <- try(build_question_request(
    question,
    create_question_policy(answered_by: reviewer),
  ))
  Ok(Nil)
}

fn load_fact(
  plan: StepPlan,
  journal: StepJournal,
) -> Result(#(StepFact, Access), Error(AgentError)) {
  use snapshot <- try(load_operation(plan, journal))
  case snapshot.fact {
    None -> start_operation(plan, journal)
    Some(_) -> require_fact(snapshot)
  }
}

fn start_operation(
  plan: StepPlan,
  journal: StepJournal,
) -> Result(#(StepFact, Access), Error(AgentError)) {
  use Nil <- try(journal.start(journal.parent, plan))
  use snapshot <- try(load_operation(plan, journal))
  require_fact(snapshot)
}

fn load_operation(
  plan: StepPlan,
  journal: StepJournal,
) -> Result(StepSnapshot, Error(AgentError)) {
  use snapshot <- try(journal.load(journal.parent, plan))
  let key = plan.step
  use Nil <- try(require_observation(
    key,
    create_named_binding(key),
    snapshot.access,
  ))
  validate_operation(plan, snapshot)
}

fn require_observation(
  key: StepKey,
  binding: Binding,
  access: Access,
) -> Result(Nil, Error(AgentError)) {
  case build_replay(Finished(Available(Nil)), pinned: binding, under: access) {
    UseRecorded(Nil) -> Ok(Nil)
    _ -> Error(workflow_error(key, WorkflowUnavailable(key.key, access)))
  }
}

fn validate_operation(
  plan: StepPlan,
  snapshot: StepSnapshot,
) -> Result(StepSnapshot, Error(AgentError)) {
  let saved = snapshot.plan
  case
    plan.step == saved.step,
    match_operations(plan.operation, saved.operation)
  {
    True, True -> Ok(snapshot)
    _, _ -> Error(workflow_error(plan.step, WorkflowChanged(plan.step.key)))
  }
}

// Compare a form's stored schema independently of its local decoder closure.
// Validate the answer with the pinned definition supplied by this workflow.
fn match_operations(first: StepOperation, second: StepOperation) -> Bool {
  case first, second {
    QuestionFor(FormQuestion(left, a), reviewer),
      QuestionFor(FormQuestion(right, b), other)
    ->
      #(left, reviewer, to_string(get_form_definition(a)))
      == #(right, other, to_string(get_form_definition(b)))
    _, _ -> first == second
  }
}

fn require_fact(
  snapshot: StepSnapshot,
) -> Result(#(StepFact, Access), Error(AgentError)) {
  case snapshot.fact {
    Some(Available(fact)) -> Ok(#(fact, snapshot.access))
    Some(Removed) ->
      Error(workflow_error(
        snapshot.plan.step,
        WorkflowResultMissing(snapshot.plan.step.key),
      ))
    None ->
      Error(workflow_error(
        snapshot.plan.step,
        WorkflowIncomplete(snapshot.plan.step.key),
      ))
  }
}

fn get_timer(
  plan: StepPlan,
  fact: StepFact,
) -> Result(StepResult(Nil), Error(AgentError)) {
  case fact {
    TimerDue(until) -> Ok(StepPaused(WaitingForTimer(until)))
    TimerElapsed -> Ok(StepDone(Nil))
    _ -> Error(workflow_error(plan.step, WorkflowChanged(plan.step.key)))
  }
}

fn get_answer(
  plan: StepPlan,
  fact: StepFact,
) -> Result(StepResult(Answer), Error(AgentError)) {
  case plan.operation, fact {
    QuestionFor(..), QuestionOpen(id) -> Ok(StepPaused(WaitingForDecision(id)))
    QuestionFor(question, _), QuestionAnswered(_, answer) ->
      validate_response(question, answer)
    _, _ -> Error(workflow_error(plan.step, WorkflowChanged(plan.step.key)))
  }
}

fn validate_response(
  question: Question,
  answer: Answer,
) -> Result(StepResult(Answer), Error(AgentError)) {
  use checked <- try(validate_answer(question, answer))
  Ok(StepDone(checked))
}

fn get_time(
  plan: StepPlan,
  fact: StepFact,
) -> Result(StepResult(Timestamp), Error(AgentError)) {
  case fact {
    ObservedTime(at) -> Ok(StepDone(at))
    _ -> Error(workflow_error(plan.step, WorkflowChanged(plan.step.key)))
  }
}

fn get_random(
  plan: StepPlan,
  fact: StepFact,
) -> Result(StepResult(BitArray), Error(AgentError)) {
  case fact {
    ObservedRandom(bytes) -> Ok(StepDone(bytes))
    _ -> Error(workflow_error(plan.step, WorkflowChanged(plan.step.key)))
  }
}

fn require_tool_entry(
  fact: StepFact,
  step: StepKey,
  effect: Effect,
) -> Result(Entry(ToolResult), Error(AgentError)) {
  case fact {
    ToolEntry(Finished(_) as entry) -> Ok(entry)
    ToolEntry(PendingEffect(actual, _) as entry) if actual == effect -> Ok(entry)
    _ -> Error(workflow_error(step, WorkflowChanged(step.key)))
  }
}

fn step_to_json(step: StepKey, stage: Bool) -> Json {
  case stage {
    True -> preprocessed_array([string(step.key)])
    False -> string(step.key)
  }
}

fn create_argument(value: input, index: Int) -> #(Position, input) {
  #(Parallel(index), value)
}

fn create_plan(
  flow: Workflow(services),
  key: String,
  target: Target(services, input, output),
  values: List(#(Position, input)),
) -> Result(Plan, Error(AgentError)) {
  let run = flow.parent.run
  let step = StepKey(run.organization, run.id, run.pin, key)
  use child <- try(require_target(target, flow.registry))
  Ok(Plan(step, child, map(values, serialize_argument(_, target))))
}

fn serialize_argument(
  value: #(Position, input),
  target: Target(services, input, output),
) -> #(Position, String) {
  let stored =
    serialize_input(value.1, target.binding, definition: target.definition)
  #(value.0, stored.body)
}

fn run_plan(
  flow: Workflow(services),
  plan: Plan,
  target: Target(services, input, output),
) -> Result(List(output), Error(AgentError)) {
  use outputs <- try(run_group(flow, plan))
  try_map(outputs, deserialize_report(_, plan.step, target))
}

fn run_group(
  flow: Workflow(services),
  plan: Plan,
) -> Result(List(Progress), Error(AgentError)) {
  use before <- try(load_progress(flow, plan))
  use pending <- try(build_pending(flow, plan, before))
  run_pending(flow, plan, before, pending.jobs)
}

fn create_replay_binding(plan: Plan) -> Binding {
  let key = plan.step
  case is_stage(plan) {
    True -> StageInvocation(key.workflow.agent, key.workflow.version, key.key)
    False -> create_named_binding(key)
  }
}

fn load_progress(
  flow: Workflow(services),
  plan: Plan,
) -> Result(List(Progress), Error(AgentError)) {
  use snapshot <- try(flow.load(flow.parent, plan))
  let key = plan.step
  let binding = create_replay_binding(plan)
  use Nil <- try(require_observation(key, binding, snapshot.access))
  validate_plan(plan, snapshot)
}

fn validate_plan(
  plan: Plan,
  snapshot: Snapshot,
) -> Result(List(Progress), Error(AgentError)) {
  case plan == snapshot.plan {
    True -> Ok(snapshot.progress)
    False -> Error(workflow_error(plan.step, WorkflowChanged(plan.step.key)))
  }
}

fn build_pending(
  flow: Workflow(services),
  plan: Plan,
  states: List(Progress),
) -> Result(Pending, Error(AgentError)) {
  let initial =
    Pending(
      flow.parent,
      plan.step,
      plan.agent,
      flow.runner,
      insert(new(), plan.step.run),
      [],
    )
  use pairs <- try(
    strict_zip(plan.inputs, states) |> map_error(invalid_group(_, plan.step)),
  )
  try_fold(pairs, initial, add_invocation)
}

fn invalid_group(_missing: Nil, step: StepKey) -> Error(AgentError) {
  workflow_error(step, WorkflowChanged(step.key))
}

fn add_invocation(
  pending: Pending,
  item: #(#(Position, String), Progress),
) -> Result(Pending, Error(AgentError)) {
  let #(#(position, body), progress) = item
  let pin = case position {
    Assigned(_, pin) | Partial(_, pin, _) -> pin
    _ -> pending.agent
  }
  let input = StoredInput(pin, body)
  use Nil <- try(validate_revision_progress(position, progress, pending.step))
  route_progress(pending, position, input, progress)
}

fn route_progress(
  pending: Pending,
  position: Position,
  input: StoredInput,
  progress: Progress,
) -> Result(Pending, Error(AgentError)) {
  case progress {
    Unstarted -> Ok(add_job(pending, Begin(pending.step, position, input)))
    Started(child) -> add_continuation(pending, child, position, input)
    Recorded(_, Removed) ->
      Error(workflow_error(
        pending.step,
        WorkflowResultMissing(pending.step.key),
      ))
    Recorded(child, Available(_)) -> add_child(pending, child)
  }
}

fn add_continuation(
  pending: Pending,
  child: RunId,
  position: Position,
  input: StoredInput,
) -> Result(Pending, Error(AgentError)) {
  use next <- try(add_child(pending, child))
  Ok(add_job(next, Continue(next.step, position, input, child)))
}

fn add_child(
  pending: Pending,
  id: RunId,
) -> Result(Pending, Error(AgentError)) {
  case contains(pending.children, id) {
    True ->
      Error(workflow_error(pending.step, WorkflowChanged(pending.step.key)))
    False -> Ok(Pending(..pending, children: insert(pending.children, id)))
  }
}

fn add_job(pending: Pending, call: Invocation) -> Pending {
  let job = Work(pending.parent, call, pending.runner)
  Pending(..pending, jobs: [job, ..pending.jobs])
}

fn run_pending(
  flow: Workflow(services),
  plan: Plan,
  before: List(Progress),
  jobs: List(Work),
) -> Result(List(Progress), Error(AgentError)) {
  case jobs {
    [] -> Ok(before)
    _ -> run_remaining(flow, plan, before, jobs)
  }
}

fn run_remaining(
  flow: Workflow(services),
  plan: Plan,
  before: List(Progress),
  jobs: List(Work),
) -> Result(List(Progress), Error(AgentError)) {
  use Nil <- try(run_workers(flow, jobs))
  use after <- try(load_progress(flow, plan))
  use _verified <- try(build_pending(flow, plan, after))
  use pairs <- try(
    strict_zip(before, after) |> map_error(invalid_group(_, plan.step)),
  )
  use _checked <- try(try_fold(pairs, plan.step, validate_transition))
  Ok(after)
}

fn run_workers(
  flow: Workflow(services),
  jobs: List(Work),
) -> Result(Nil, Error(AgentError)) {
  case jobs {
    [work] -> run_single(work, flow)
    _ -> flow.schedule(reverse(jobs), run_worker)
  }
}

fn run_single(
  work: Work,
  flow: Workflow(services),
) -> Result(Nil, Error(AgentError)) {
  case work.invocation.position {
    Parallel(_) | Assigned(..) | Partial(..) ->
      flow.schedule([work], run_worker)
    _ -> run_worker(work)
  }
}

fn run_worker(work: Work) -> Result(Nil, Error(AgentError)) {
  let call = work.invocation
  use report <- try(work.runner.run(work.parent, call))
  use Nil <- try(validate_revision_child(call.position, report.child, call.step))
  use Nil <- try(validate_child(call, report))
  work.runner.save(work.parent, call, report)
}

fn validate_child(
  call: Invocation,
  report: Report,
) -> Result(Nil, Error(AgentError)) {
  case call {
    Continue(_, _, _, child) if child != report.child ->
      Error(workflow_error(call.step, WorkflowChanged(call.step.key)))
    _ -> validate_report(call, report)
  }
}

fn validate_report(
  call: Invocation,
  report: Report,
) -> Result(Nil, Error(AgentError)) {
  case report.child, report.result {
    id, _ if id == call.step.run ->
      Error(workflow_error(call.step, WorkflowChanged(call.step.key)))
    _, Ok(value) if value.pin != call.input.pin ->
      Error(workflow_error(call.step, WorkflowChanged(call.step.key)))
    _, _ -> Ok(Nil)
  }
}

fn validate_transition(
  step: StepKey,
  transition: #(Progress, Progress),
) -> Result(StepKey, Error(AgentError)) {
  case transition {
    #(Unstarted, _) -> Ok(step)
    #(Started(first), Recorded(last, _)) if first == last -> Ok(step)
    #(before, after) if before == after -> Ok(step)
    _ -> Error(workflow_error(step, WorkflowChanged(step.key)))
  }
}

fn deserialize_report(
  progress: Progress,
  step: StepKey,
  target: Target(services, input, output),
) -> Result(output, Error(AgentError)) {
  use output <- try(get_report(progress, step))
  deserialize_output(output, target.binding, definition: target.definition)
}

fn get_report(
  progress: Progress,
  step: StepKey,
) -> Result(StoredOutput, Error(AgentError)) {
  case progress {
    Recorded(_, Available(Ok(output))) -> Ok(output)
    Recorded(_, Available(Error(failure))) -> Error(failure)
    _ -> Error(workflow_error(step, WorkflowIncomplete(step.key)))
  }
}

fn workflow_error(step: StepKey, cause: WorkflowFailure) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(
    Some(step.run),
    None,
    WorkflowFailed(cause),
  ))
}

fn deserialize_branch(
  progress: Progress,
  step: StepKey,
  target: Target(services, input, output),
) -> Result(BranchReport(output), Error(AgentError)) {
  use child, stored <- apply_branch_reader(progress, step)
  deserialize_success(child, stored, target)
}

fn apply_branch_reader(
  progress: Progress,
  step: StepKey,
  read: fn(RunId, StoredOutput) ->
    Result(BranchReport(output), Error(AgentError)),
) -> Result(BranchReport(output), Error(AgentError)) {
  case progress {
    Recorded(child, Available(Error(cause))) ->
      Ok(BranchReport(child, Error(cause)))
    Recorded(child, Available(Ok(stored))) -> read(child, stored)
    _ -> Error(workflow_error(step, WorkflowIncomplete(step.key)))
  }
}

fn deserialize_success(
  child: RunId,
  stored: StoredOutput,
  target: Target(services, input, output),
) -> Result(BranchReport(output), Error(AgentError)) {
  use value <- try(deserialize_output(
    stored,
    target.binding,
    definition: target.definition,
  ))
  Ok(BranchReport(child, Ok(value)))
}

fn validate_writer(
  step: StepKey,
  writer: Writer,
) -> Result(Nil, Error(AgentError)) {
  case writer.organization == step.organization {
    True -> Ok(Nil)
    False -> Error(workflow_error(step, WorkflowChanged(step.key)))
  }
}

fn validate_review_origin(
  driver: ReviewDriver(services, draft, verdict),
  writer: Writer,
  pin: Pin,
) -> Result(Nil, Error(AgentError)) {
  let run = driver.flow.parent.run
  let step = StepKey(run.organization, run.id, run.pin, driver.review_key)
  let identity = #(
    driver.writer_key == driver.review_key,
    writer.pin == pin,
    writer.run == run.id,
  )
  case identity {
    #(False, True, False) -> Ok(Nil)
    _ -> Error(workflow_error(step, WorkflowChanged(step.key)))
  }
}

fn get_round_key(key: String, number: Int) -> String {
  key <> "/round-" <> int_to_string(number)
}

fn run_round(
  driver: ReviewDriver(services, draft, verdict),
  state: RoundState(draft, verdict),
) -> Result(RevisionResult(draft, verdict), Error(AgentError)) {
  let reviewer = driver.stage.reviewer
  use round <- try(run_review_step(
    driver.flow,
    key: get_round_key(driver.review_key, state.number),
    reviewer: reviewer.binding,
    definition: reviewer.definition,
    writer: state.original.writer,
    draft: state.original.draft,
    accepted: driver.stage.accepted,
  ))
  use receipt <- try(driver.journal.load(driver.flow.parent, round))
  let record = ReviewRecord(round, receipt)
  use cursor <- try(build_round_cursor(state.previous, record))
  case state.number == driver.stage.rounds {
    True -> get_last_review(cursor.progress, record, state.reversed)
    False -> handle_review(driver, state, record, cursor)
  }
}

fn require_boundary(
  result: RevisionResult(draft, verdict),
  stage: RevisionStage(services, draft, verdict),
  step: StepKey,
  writer: Pin,
  key: String,
) -> Result(
  #(List(ReviewRecord(draft, verdict)), ReviewRound(draft, verdict)),
  Error(AgentError),
) {
  use #(history, progress) <- try(get_boundary_progress(result, step))
  use Nil <- try(validate_rejections(
    history,
    step,
    writer,
    key,
    stage.accepted,
    1,
  ))
  case progress, length(history) == stage.rounds {
    FeedbackPending(round), True -> Ok(#(history, round))
    _, _ -> Error(workflow_error(step, WorkflowChanged(step.key)))
  }
}

fn get_boundary_progress(
  result: RevisionResult(draft, verdict),
  step: StepKey,
) -> Result(
  #(List(ReviewRecord(draft, verdict)), ReviewProgress(draft, verdict)),
  Error(AgentError),
) {
  case result {
    ReviewBoundary([first, ..rest] as history) -> {
      use progress <- try(get_review_progress(first, rest))
      Ok(#(history, progress))
    }
    _ -> Error(workflow_error(step, WorkflowChanged(step.key)))
  }
}

fn validate_rejections(
  history: List(ReviewRecord(draft, verdict)),
  step: StepKey,
  writer: Pin,
  key: String,
  accepted: fn(verdict) -> Bool,
  number: Int,
) -> Result(Nil, Error(AgentError)) {
  case history {
    [] -> Ok(Nil)
    [record, ..rest] -> {
      let expected = StepKey(..step, key: get_round_key(key, number))
      use Nil <- try(validate_rejection(
        record.round,
        expected,
        writer,
        accepted,
        step,
      ))
      validate_rejections(rest, step, writer, key, accepted, number + 1)
    }
  }
}

fn validate_rejection(
  round: ReviewRound(draft, verdict),
  expected: StepKey,
  writer: Pin,
  accepted: fn(verdict) -> Bool,
  step: StepKey,
) -> Result(Nil, Error(AgentError)) {
  case
    round.step == expected,
    round.writer.pin == writer,
    accepted(round.verdict)
  {
    True, True, False -> Ok(Nil)
    _, _, _ -> Error(workflow_error(step, WorkflowChanged(step.key)))
  }
}

fn load_review_answer(
  request: ReviewRequest(draft, verdict),
  snapshot: ReviewSnapshot(draft, verdict),
) -> Result(Option(ReviewAnswer), Error(AgentError)) {
  let step = request.step
  let saved = snapshot.decision
  use Nil <- try(require_observation(
    step,
    create_named_binding(step),
    snapshot.access,
  ))
  use Nil <- try(validate_review_request(request, saved))
  get_review_reply(step, saved.id, saved.version, snapshot.reply)
}

fn validate_review_request(
  request: ReviewRequest(draft, verdict),
  saved: Decision(Content(ReviewRequest(draft, verdict))),
) -> Result(Nil, Error(AgentError)) {
  case
    saved.details,
    saved.organization == request.step.organization,
    saved.action
  {
    Removed, _, _ ->
      Error(workflow_error(
        request.step,
        WorkflowResultMissing(request.step.key),
      ))
    Available(details), True, None if details == request -> Ok(Nil)
    _, _, _ ->
      Error(workflow_error(request.step, WorkflowChanged(request.step.key)))
  }
}

fn get_review_reply(
  step: StepKey,
  id: DecisionId,
  version: DecisionVersion,
  reply: Option(ReviewReply),
) -> Result(Option(ReviewAnswer), Error(AgentError)) {
  case reply {
    None -> Ok(None)
    Some(saved) if saved.id != id || saved.version != version ->
      Error(workflow_error(step, WorkflowChanged(step.key)))
    Some(ReviewReply(answer: Removed, ..)) ->
      Error(workflow_error(step, WorkflowResultMissing(step.key)))
    Some(ReviewReply(answer: Available(choice), ..)) -> Ok(Some(choice))
  }
}

fn apply_review_answer(
  request: ReviewRequest(draft, verdict),
  final: ReviewRound(draft, verdict),
  answer: ReviewAnswer,
  rounds: Int,
) -> Result(StepResult(ReviewResolution(draft, verdict)), Error(AgentError)) {
  case answer {
    AcceptDraft(number) if number > 0 -> find_reviewed_draft(request, number)
    AcceptDraft(_) ->
      Error(workflow_error(request.step, WorkflowChanged(request.step.key)))
    SendFeedback -> Ok(StepDone(FeedbackRequested(final)))
    StopReview ->
      Ok(StepDone(ReviewStopped(StoppedAtLimit(RoundLimit(rounds)))))
  }
}

fn find_reviewed_draft(
  request: ReviewRequest(draft, verdict),
  number: Int,
) -> Result(StepResult(ReviewResolution(draft, verdict)), Error(AgentError)) {
  case drop(request.history, number - 1) {
    [record, ..] -> Ok(StepDone(DraftSelected(number, record.round.draft)))
    [] -> Error(workflow_error(request.step, WorkflowChanged(request.step.key)))
  }
}

fn build_round_cursor(
  previous: Option(ReviewCursor(draft, verdict)),
  record: ReviewRecord(draft, verdict),
) -> Result(ReviewCursor(draft, verdict), Error(AgentError)) {
  case previous {
    None -> build_review_cursor(record, new(), new())
    Some(cursor) -> get_next_review(cursor, record)
  }
}

fn get_last_review(
  progress: ReviewProgress(draft, verdict),
  record: ReviewRecord(draft, verdict),
  reversed: List(ReviewRecord(draft, verdict)),
) -> Result(RevisionResult(draft, verdict), Error(AgentError)) {
  case progress {
    AcceptedDraft(draft) ->
      Ok(RevisionAccepted(draft, reverse([record, ..reversed])))
    FeedbackPending(_) -> Ok(ReviewBoundary(reverse([record, ..reversed])))
    AwaitingRevision(_) ->
      Error(workflow_error(
        record.round.step,
        WorkflowChanged(record.round.step.key),
      ))
  }
}

fn handle_review(
  driver: ReviewDriver(services, draft, verdict),
  state: RoundState(draft, verdict),
  record: ReviewRecord(draft, verdict),
  cursor: ReviewCursor(draft, verdict),
) -> Result(RevisionResult(draft, verdict), Error(AgentError)) {
  case cursor.progress {
    AcceptedDraft(draft) ->
      Ok(RevisionAccepted(draft, reverse([record, ..state.reversed])))
    FeedbackPending(round) -> save_round_feedback(driver, state, round)
    AwaitingRevision(_) -> run_next_revision(driver, state, record, cursor)
  }
}

fn save_round_feedback(
  driver: ReviewDriver(services, draft, verdict),
  state: RoundState(draft, verdict),
  round: ReviewRound(draft, verdict),
) -> Result(RevisionResult(draft, verdict), Error(AgentError)) {
  use receipt <- try(
    save_review_feedback(round, driver.journal.commit(driver.flow.parent, _)),
  )
  let saved = ReviewRecord(round, receipt)
  use cursor <- try(build_round_cursor(state.previous, saved))
  run_next_revision(driver, state, saved, cursor)
}

fn run_next_revision(
  driver: ReviewDriver(services, draft, verdict),
  state: RoundState(draft, verdict),
  record: ReviewRecord(draft, verdict),
  cursor: ReviewCursor(draft, verdict),
) -> Result(RevisionResult(draft, verdict), Error(AgentError)) {
  let writer = driver.stage.writer
  let number = state.number + 1
  use revised <- try(run_revision_step(
    driver.flow,
    key: get_round_key(driver.writer_key, number),
    writer: writer.binding,
    definition: writer.definition,
    review: record,
  ))
  case contains(cursor.children, revised.writer.run) {
    True ->
      Error(workflow_error(
        record.round.step,
        WorkflowChanged(record.round.step.key),
      ))
    False ->
      run_round(
        driver,
        RoundState(number, revised, Some(cursor), [record, ..state.reversed]),
      )
  }
}

fn get_review_action(
  writer: Writer,
  reviewer: RunId,
  accepted: Bool,
) -> ReviewAction {
  case accepted {
    True -> DraftAccepted
    False -> {
      let RunId(id) = reviewer
      let source = InputSource("workflow_review", uuid_to_string(id))
      ReturnFeedback(InputKey(writer.organization, writer.session, source))
    }
  }
}

fn save_rejection(
  round: ReviewRound(draft, verdict),
  key: InputKey,
  commit: fn(ReviewRound(draft, verdict)) ->
    Result(FeedbackReceipt, Error(AgentError)),
) -> Result(Option(FeedbackReceipt), Error(AgentError)) {
  use Nil <- try(validate_writer(round.step, round.writer))
  use Nil <- try(validate_feedback_key(round))
  use receipt <- try(commit(round))
  use Nil <- try(validate_feedback_receipt(round, key, receipt))
  Ok(Some(receipt))
}

fn validate_feedback_receipt(
  round: ReviewRound(draft, verdict),
  key: InputKey,
  receipt: FeedbackReceipt,
) -> Result(Nil, Error(AgentError)) {
  let expected = #(round.step, round.writer, key)
  case #(receipt.step, receipt.writer, receipt.key) == expected {
    True -> Ok(Nil)
    False -> Error(workflow_error(round.step, WorkflowChanged(round.step.key)))
  }
}

fn validate_feedback_key(
  round: ReviewRound(draft, verdict),
) -> Result(Nil, Error(AgentError)) {
  case round.action == get_review_action(round.writer, round.reviewer, False) {
    True -> Ok(Nil)
    False -> Error(workflow_error(round.step, WorkflowChanged(round.step.key)))
  }
}

fn build_review_cursor(
  record: ReviewRecord(draft, verdict),
  steps: Set(StepKey),
  children: Set(RunId),
) -> Result(ReviewCursor(draft, verdict), Error(AgentError)) {
  let round = record.round
  use Nil <- try(validate_writer(round.step, round.writer))
  use Nil <- try(validate_review_children(round, steps, children))
  use progress <- try(get_record_progress(record))
  Ok(ReviewCursor(
    progress,
    insert(steps, round.step),
    children |> insert(round.writer.run) |> insert(round.reviewer),
  ))
}

fn validate_review_children(
  round: ReviewRound(draft, verdict),
  steps: Set(StepKey),
  children: Set(RunId),
) -> Result(Nil, Error(AgentError)) {
  let writer = round.writer.run
  let reviewer = round.reviewer
  let parent = round.step.run
  let reused = #(
    contains(steps, round.step),
    contains(children, writer),
    contains(children, reviewer),
  )
  let aliases = #(writer == reviewer, parent == writer, parent == reviewer)
  case reused, aliases {
    #(False, False, False), #(False, False, False) -> Ok(Nil)
    _, _ -> Error(workflow_error(round.step, WorkflowChanged(round.step.key)))
  }
}

fn get_record_progress(
  record: ReviewRecord(draft, verdict),
) -> Result(ReviewProgress(draft, verdict), Error(AgentError)) {
  let round = record.round
  case round.action {
    DraftAccepted -> get_accepted_progress(record)
    ReturnFeedback(key) -> get_rejection_progress(round, key, record.receipt)
  }
}

fn get_accepted_progress(
  record: ReviewRecord(draft, verdict),
) -> Result(ReviewProgress(draft, verdict), Error(AgentError)) {
  let step = record.round.step
  case record.receipt {
    None -> Ok(AcceptedDraft(record.round.draft))
    Some(_) -> Error(workflow_error(step, WorkflowChanged(step.key)))
  }
}

fn get_rejection_progress(
  round: ReviewRound(draft, verdict),
  key: InputKey,
  receipt: Option(FeedbackReceipt),
) -> Result(ReviewProgress(draft, verdict), Error(AgentError)) {
  use Nil <- try(validate_feedback_key(round))
  case receipt {
    None -> Ok(FeedbackPending(round))
    Some(saved) -> {
      use Nil <- try(validate_feedback_receipt(round, key, saved))
      Ok(AwaitingRevision(saved))
    }
  }
}

fn get_next_review(
  cursor: ReviewCursor(draft, verdict),
  record: ReviewRecord(draft, verdict),
) -> Result(ReviewCursor(draft, verdict), Error(AgentError)) {
  let step = record.round.step
  case cursor.progress {
    AwaitingRevision(previous) -> {
      use Nil <- try(validate_revision(previous, record))
      build_review_cursor(record, cursor.steps, cursor.children)
    }
    AcceptedDraft(_) | FeedbackPending(_) ->
      Error(workflow_error(step, WorkflowChanged(step.key)))
  }
}

fn validate_revision(
  previous: FeedbackReceipt,
  record: ReviewRecord(draft, verdict),
) -> Result(Nil, Error(AgentError)) {
  let step = record.round.step
  let writer = record.round.writer
  let expected_step = StepKey(..previous.step, key: step.key)
  let expected_writer = Writer(..previous.writer, run: writer.run)
  case
    #(step, writer) == #(expected_step, expected_writer),
    is_later_receipt(previous, record.receipt)
  {
    True, True -> Ok(Nil)
    _, _ -> Error(workflow_error(previous.step, WorkflowChanged(step.key)))
  }
}

fn is_later_receipt(
  previous: FeedbackReceipt,
  next: Option(FeedbackReceipt),
) -> Bool {
  case next {
    None -> True
    Some(saved) -> saved.accepted_position > previous.accepted_position
  }
}

fn run_single_branch(
  flow: Workflow(services),
  plan: Plan,
  target: Target(services, input, output),
) -> Result(BranchReport(output), Error(AgentError)) {
  use results <- try(run_group(flow, plan))
  use progress <- try(first(results) |> map_error(invalid_group(_, plan.step)))
  deserialize_branch(progress, plan.step, target)
}

fn get_revision_receipt(
  review: ReviewRecord(draft, verdict),
) -> Result(FeedbackReceipt, Error(AgentError)) {
  use progress <- try(get_review_progress(review, []))
  let step = review.round.step
  case progress {
    AwaitingRevision(receipt) -> Ok(receipt)
    FeedbackPending(_) | AcceptedDraft(_) ->
      Error(workflow_error(step, WorkflowChanged(step.key)))
  }
}

fn validate_revision_plan(
  plan: Plan,
  receipt: FeedbackReceipt,
) -> Result(Nil, Error(AgentError)) {
  let step = plan.step
  let original = StepKey(..step, key: receipt.step.key)
  case
    #(original, plan.agent) == #(receipt.step, receipt.writer.pin),
    step.key == receipt.step.key
  {
    True, False -> Ok(Nil)
    _, _ -> Error(workflow_error(step, WorkflowChanged(step.key)))
  }
}

fn validate_revision_progress(
  position: Position,
  progress: Progress,
  step: StepKey,
) -> Result(Nil, Error(AgentError)) {
  case progress {
    Unstarted -> Ok(Nil)
    Started(child) | Recorded(child, _) ->
      validate_revision_child(position, child, step)
  }
}

fn validate_revision_child(
  position: Position,
  child: RunId,
  step: StepKey,
) -> Result(Nil, Error(AgentError)) {
  case position {
    Revising(receipt) -> validate_new_writer(receipt, child, step)
    _ -> Ok(Nil)
  }
}

fn validate_new_writer(
  receipt: FeedbackReceipt,
  child: RunId,
  step: StepKey,
) -> Result(Nil, Error(AgentError)) {
  let RunId(id) = child
  case
    child == receipt.writer.run,
    uuid_to_string(id) == receipt.key.source.id
  {
    False, False -> Ok(Nil)
    _, _ -> Error(workflow_error(step, WorkflowChanged(step.key)))
  }
}

fn require_workflow_parent(parent: Run, input: StoredInput) {
  case parent.status, parent.pin == input.pin {
    Running, True -> Ok(Nil)
    _, _ ->
      Error(
        agent_error_to_dream_error(AgentError(Some(parent.id), None, RunChanged)),
      )
  }
}

fn require_callback(path, contract) {
  case path {
    Script(expected) if expected == contract -> Ok(Nil)
    _ -> Error(create_error(DefinitionUnavailable))
  }
}
