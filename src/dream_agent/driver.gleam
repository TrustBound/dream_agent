//// Advance a single model request through the same transition used by a
//// standalone harness. The journal controls persistence, ownership and
//// authorization. A saved observation never requires an adapter to replay.

import dream_access.{type AudienceAccess}
import dream_agent/action.{type AttemptId}
import dream_agent/config.{type Registry, find_provider}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/history.{
  type Selection, require_organization, run_fallback_attempt,
}
import dream_agent/identity.{type RunId}
import dream_agent/limit.{type Shape, TurnLimit}
import dream_agent/outcome.{
  type Reason, AttemptConflict, ContentRemoved, LimitReached, ModelStepMismatch,
  ModelStepUnavailable, ModelTaskFailed, ModelTaskInterrupted,
}
import dream_agent/provider.{
  type Admission, type AttemptOutcome, type AttemptResult, type CachePolicy,
  type Effort, type FailureGuidance, type Model, type ModelAttempt,
  type ModelEvent, type ModelReceipt, type ModelRequest, type ModelResponse,
  type Provider, type ProviderState, type ServerContext, BudgetRefused,
  ModelAttempt, ModelFailed, ModelReceived, ModelRequest, NotAdmitted, Recorded,
  Terminal, Unreconciled, match_receipt, run_attempt,
}
import dream_agent/replay.{type Binding}
import dream_agent/turn.{
  type ModelWork, type State, type StepPosition, type StepRequest, ModelWork,
  NeedModel, apply_reply, create_fallback_reply, create_reply,
  get_completed_turns, get_plan, get_request_input, get_request_position,
}
import dream_errors.{type Error}
import gleam/erlang/process.{type Pid, type Subject, send}
import gleam/erlang/reference.{type Reference}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

/// Stable private address of one logical request within a pinned run.
/// An attempt ID identifies a billable send, separately from this address.
pub type ModelScope {
  /// The caller restores the same reference when rebuilding the step.
  ModelScope(
    organization: String,
    run: RunId,
    definition: Binding,
    reference: String,
  )
}

/// The driver derives execution and position from the actual pending request.
pub type ModelKey {
  /// Persist the scope and coordinates with the dispatched attempt.
  ModelKey(scope: ModelScope, position: StepPosition)
}

/// Inputs the framework cannot derive from the pending model work.
/// Reauthorize the history and any server state for the current audience.
pub type RequestSettings {
  /// Use the same settings on recovery, including an explicit output limit.
  RequestSettings(
    effort: Effort,
    max_output_tokens: Int,
    cache: CachePolicy,
    context: ServerContext,
    state: Option(ProviderState),
    cache_key: String,
  )
}

/// A durable store returns the actual scope and original request it read.
/// It must refuse unauthorized reads. Only a vacant step carries dispatch
/// capabilities. Missing bodies are distinct from a step that never started.
pub type ModelEntry(turn, budget) {
  /// Supply an unused billable ID. The admission callback must claim the
  /// vacant key and commit its request and budget facts before returning Ok.
  /// The finish callback must commit the complete outcome before returning Ok.
  Vacant(
    attempt: AttemptId,
    provider: Provider,
    admission: Admission(turn, budget),
    events: Subject(ModelEvent),
  )
  /// A start may already have reached the provider. Never resend it here.
  Started(key: ModelKey, attempt: ModelAttempt)
  /// Preserve the disposition, including provider failure or refusal.
  Settled(key: ModelKey, attempt: ModelAttempt, outcome: AttemptOutcome(budget))
  /// A retained record has lost its required payload.
  MissingBody
}

/// Private progress of a single driver invocation. A durable commitment is
/// distinct from the evaluator's goal assessment and from completion of a run.
pub type ModelProgress(services, output, budget) {
  /// Only a committed response can advance the original or rebuilt state.
  Advanced(attempt: AttemptId, state: State(services, output))
  /// Wait for evidence about the existing attempt. This schedules no retry.
  Reconcile(attempt: AttemptId)
  /// Preserve an unacknowledged result and its storage failure for recovery.
  Unconfirmed(
    attempt: AttemptId,
    outcome: AttemptOutcome(budget),
    error: Error(AgentError),
  )
  /// The recorded refusal or failure did not produce a model response.
  Stopped(attempt: AttemptId, outcome: AttemptOutcome(budget))
}

/// Private stop capability scoped to one local invocation. Never publish
/// it as run history, a public update or a durable authority record.
pub opaque type ModelTask {
  ModelTask(handle: #(Pid, Reference))
}

/// The trusted harness resolves the authorized record and decides whether
/// a reconciled failure warrants switching providers. Keep errors private.
pub type FallbackStore(services, journal, turn, budget) {
  /// Load the exact journal entry under current access. Select returns
  /// None to keep the original failure. Verify prior exposure and any
  /// previous route in the same transaction as destination admission.
  FallbackStore(
    registry: Registry(services),
    load: fn(ModelKey) -> Result(ModelEntry(turn, budget), Error(AgentError)),
    select: fn(ModelKey, AttemptId, Model, Error(AgentError), FailureGuidance) ->
      Result(Option(ModelAttempt), Error(AgentError)),
    journal: journal,
    read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
    admission: Admission(turn, budget),
  )
}

/// The authorized journal resolves the current attempt for this step.
/// Recheck the pinned definition, source access and switch receipt on load.
pub type ManagedEntry(turn, budget) {
  /// Use the existing primary attempt journal before a switch.
  Primary(entry: ModelEntry(turn, budget))
  /// A committed switch links the original and the admitted replacement.
  /// Load the actual authorized request sent. None means the destination
  /// has no confirmed outcome and must be reconciled without resending.
  Switched(
    key: ModelKey,
    original: ModelAttempt,
    destination: ModelAttempt,
    outcome: Option(AttemptOutcome(budget)),
  )
}

type TaskResult(value) {
  Delivered(value)
  Interrupted
  TaskFailed
}

type Pending(services, output) {
  Pending(
    state: State(services, output),
    step: StepRequest(ModelWork, ModelResponse),
    key: ModelKey,
    request: ModelRequest,
  )
}

type Progress(services, output, budget) =
  Result(ModelProgress(services, output, budget), Error(AgentError))

/// Inspect one pending model request and consult its authorized journal.
/// Only an explicit vacancy can proceed to admission. The store must check
/// the current owner, policy and unique step key inside its write transactions.
/// Returning a failed finish never applies a provisional response.
///
/// ### Drive the current model request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/durable_model.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/driver.{
///   type ModelEntry, type ModelKey, type ModelProgress, type ModelScope,
///   type RequestSettings, run_model_step,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/turn.{type State}
/// import dream_errors.{type Error}
///
/// pub fn durable_model(
///   state: State(services, output),
///   load: fn(ModelKey) -> Result(ModelEntry(turn, budget), Error(AgentError)),
///   scope scope: ModelScope,
///   settings settings: RequestSettings,
/// ) -> Result(ModelProgress(services, output, budget), Error(AgentError)) {
///   run_model_step(state, load, scope:, settings:)
/// }
/// ```
pub fn run_model_step(
  state: State(services, output),
  load: fn(ModelKey) -> Result(ModelEntry(turn, budget), Error(AgentError)),
  scope scope: ModelScope,
  settings settings: RequestSettings,
) -> Result(ModelProgress(services, output, budget), Error(AgentError)) {
  use pending <- try(require_model(state, scope, settings))
  use entry <- try(load(pending.key))
  route_entry(pending, entry)
}

/// Run one model step in a monitored worker. Supply a fresh private
/// subject owned by the harness to receive the stop capability. The
/// caller waits for a result and its death interrupts unfinished work.
/// Every store callback must work in the worker process and recheck
/// authority and cancellation at commit. Reconcile any interrupted send.
///
/// ### Interrupt a local model worker <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/model_task.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/driver.{
///   type ModelEntry, type ModelKey, type ModelProgress, type ModelScope,
///   type ModelTask, type RequestSettings, run_model_task, stop_model_task,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/turn.{type State}
/// import dream_errors.{type Error}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn drive_task(
///   state: State(services, output),
///   load: fn(ModelKey) -> Result(ModelEntry(turn, budget), Error(AgentError)),
///   started: Subject(ModelTask),
///   scope scope: ModelScope,
///   settings settings: RequestSettings,
/// ) -> Result(ModelProgress(services, output, budget), Error(AgentError)) {
///   run_model_task(state, load, started, scope:, settings:)
/// }
///
/// pub fn interrupt_task(task: ModelTask) -> Nil {
///   stop_model_task(task)
/// }
/// ```
pub fn run_model_task(
  state: State(services, output),
  load: fn(ModelKey) -> Result(ModelEntry(turn, budget), Error(AgentError)),
  started: Subject(ModelTask),
  scope scope: ModelScope,
  settings settings: RequestSettings,
) -> Result(ModelProgress(services, output, budget), Error(AgentError)) {
  let work = #(state, load, scope, settings)
  handle_result(run_worker(work, run_step, started, handle_started), scope)
}

/// Request interruption of this task only. Delivery is asynchronous.
/// If completion wins, the existing result is preserved. The caller of
/// `run_model_task` observes interruption after the worker has exited.
/// Commit durable cancellation separately before using this capability.
///
/// ### Interrupt a local model worker <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/model_task.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/driver.{
///   type ModelEntry, type ModelKey, type ModelProgress, type ModelScope,
///   type ModelTask, type RequestSettings, run_model_task, stop_model_task,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/turn.{type State}
/// import dream_errors.{type Error}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn drive_task(
///   state: State(services, output),
///   load: fn(ModelKey) -> Result(ModelEntry(turn, budget), Error(AgentError)),
///   started: Subject(ModelTask),
///   scope scope: ModelScope,
///   settings settings: RequestSettings,
/// ) -> Result(ModelProgress(services, output, budget), Error(AgentError)) {
///   run_model_task(state, load, started, scope:, settings:)
/// }
///
/// pub fn interrupt_task(task: ModelTask) -> Nil {
///   stop_model_task(task)
/// }
/// ```
pub fn stop_model_task(task: ModelTask) -> Nil {
  stop_worker(task.handle)
}

/// Inspect an authorized model step for fallback. None leaves the recorded
/// disposition unchanged. A selected destination retains its own attempt
/// identity even when admission or settlement fails. Reconcile uncertain
/// results by identity before requesting another dispatch.
///
/// ### Select a fallback for a recorded failure <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/selected_fallback.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/action.{type AttemptId}
/// import dream_agent/driver.{type FallbackStore, type ModelKey, run_fallback}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/provider.{type AttemptResult, type ModelEvent}
/// import dream_errors.{type Error}
/// import gleam/erlang/process.{type Subject}
/// import gleam/option.{type Option}
///
/// pub fn selected_fallback(
///   key: ModelKey,
///   store: FallbackStore(services, journal, turn, budget),
///   audience: AudienceAccess,
///   events: Subject(ModelEvent),
/// ) -> Result(Option(#(AttemptId, AttemptResult(budget))), Error(AgentError)) {
///   run_fallback(key, store, for: audience, events:)
/// }
/// ```
pub fn run_fallback(
  key: ModelKey,
  store: FallbackStore(services, journal, turn, budget),
  for audience: AudienceAccess,
  events events: Subject(ModelEvent),
) -> Result(Option(#(AttemptId, AttemptResult(budget))), Error(AgentError)) {
  use organization <- try(require_organization(audience))
  use Nil <- try(require_scope(key, organization))
  use entry <- try(store.load(key))
  use destination <- try(get_destination(entry, key, store.select))
  case destination {
    None -> Ok(None)
    Some(attempt) -> {
      use provider <- try(find_provider(attempt.request.model, store.registry))
      let result =
        run_fallback_attempt(
          attempt,
          provider,
          store.admission,
          journal: store.journal,
          read: store.read,
          for: audience,
          events:,
        )
      Ok(Some(#(attempt.id, result)))
    }
  }
}

/// Advance a managed step using its resolved per-agent turn allowance.
/// Count completed tool batches in the restored state. A recorded switch
/// or primary attempt is recoverable even when no new turn can start.
/// Recheck authority, budget and current ownership at admission and commit.
///
/// ### Recover a managed model step under its resolved controls <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/managed_step.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/driver.{
///   type ManagedEntry, type ModelKey, type ModelProgress, type ModelScope,
///   type RequestSettings, run_managed_step,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/limit.{type Shape}
/// import dream_agent/turn.{type State}
/// import dream_errors.{type Error}
///
/// pub fn managed_step(
///   state: State(services, output),
///   load: fn(ModelKey) -> Result(ManagedEntry(turn, budget), Error(AgentError)),
///   scope: ModelScope,
///   settings: RequestSettings,
///   shape: Shape,
/// ) -> Result(ModelProgress(services, output, budget), Error(AgentError)) {
///   run_managed_step(state, load, scope:, settings:, shape:)
/// }
/// ```
pub fn run_managed_step(
  state: State(services, output),
  load: fn(ModelKey) -> Result(ManagedEntry(turn, budget), Error(AgentError)),
  scope scope: ModelScope,
  settings settings: RequestSettings,
  shape shape: Shape,
) -> Result(ModelProgress(services, output, budget), Error(AgentError)) {
  use pending <- try(require_model(state, scope, settings))
  use entry <- try(load(pending.key))
  case entry {
    Primary(primary) -> {
      use Nil <- try(require_turn(primary, pending, shape))
      route_entry(pending, primary)
    }
    Switched(key, original, destination, outcome) -> {
      use Nil <- try(validate_record(pending, key, original))
      use _ <- try(validate_destination(Some(destination), original.id, scope))
      use Nil <- try(require_portable_request(pending, destination.request))
      recover_switch(pending, destination, outcome)
    }
  }
}

/// Run a managed step in the same monitored worker as a model task.
/// Keep the stop handle private to this invocation. A lost worker must
/// recover through the journal before dispatch can continue.
///
/// ### Run a managed step in a monitored worker <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/managed_task.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/driver.{
///   type ManagedEntry, type ModelKey, type ModelProgress, type ModelScope,
///   type ModelTask, type RequestSettings, run_managed_task,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/limit.{type Shape}
/// import dream_agent/turn.{type State}
/// import dream_errors.{type Error}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn managed_task(
///   state: State(services, output),
///   load: fn(ModelKey) -> Result(ManagedEntry(turn, budget), Error(AgentError)),
///   started: Subject(ModelTask),
///   scope: ModelScope,
///   settings: RequestSettings,
///   shape: Shape,
/// ) -> Result(ModelProgress(services, output, budget), Error(AgentError)) {
///   run_managed_task(state, load, started, scope:, settings:, shape:)
/// }
/// ```
pub fn run_managed_task(
  state: State(services, output),
  load: fn(ModelKey) -> Result(ManagedEntry(turn, budget), Error(AgentError)),
  started: Subject(ModelTask),
  scope scope: ModelScope,
  settings settings: RequestSettings,
  shape shape: Shape,
) -> Result(ModelProgress(services, output, budget), Error(AgentError)) {
  let work = #(state, load, scope, settings, shape)
  handle_result(
    run_worker(work, run_controlled_step, started, handle_started),
    scope,
  )
}

fn require_model(
  state: State(services, output),
  scope: ModelScope,
  settings: RequestSettings,
) -> Result(Pending(services, output), Error(AgentError)) {
  use plan <- try(get_plan(state))
  case plan {
    NeedModel(step) -> {
      let key = ModelKey(scope, get_request_position(step))
      Ok(Pending(
        state,
        step,
        key,
        build_request(get_request_input(step), scope, settings),
      ))
    }
    _ -> Error(create_problem(scope, ModelStepUnavailable))
  }
}

fn require_scope(key: ModelKey, organization: String) {
  case key.scope.organization == organization {
    True -> Ok(Nil)
    False -> Error(create_problem(key.scope, ModelStepMismatch))
  }
}

fn get_destination(entry: ModelEntry(turn, budget), key: ModelKey, select) {
  case entry {
    MissingBody -> Error(create_problem(key.scope, ContentRemoved))
    Started(..) | Vacant(..) ->
      Error(create_problem(key.scope, ModelStepUnavailable))
    Settled(actual, attempt, outcome) ->
      select_destination(key, actual, attempt, outcome, select)
  }
}

fn select_destination(
  key: ModelKey,
  actual: ModelKey,
  attempt: ModelAttempt,
  outcome,
  select,
) {
  case #(actual, attempt.request.reference) == #(key, key.scope.reference) {
    False -> Error(create_problem(key.scope, ModelStepMismatch))
    True -> handle_failure(key, attempt, outcome, select)
  }
}

fn handle_failure(key: ModelKey, attempt: ModelAttempt, outcome, select) {
  case outcome {
    BudgetRefused(_) | ModelReceived(..) | ModelFailed(_, _, Terminal) ->
      Ok(None)
    ModelFailed(_, reason, guidance) -> {
      use destination <- try(select(
        key,
        attempt.id,
        attempt.request.model,
        reason,
        guidance,
      ))
      validate_destination(destination, attempt.id, key.scope)
    }
  }
}

fn validate_destination(
  destination: Option(ModelAttempt),
  original: AttemptId,
  scope: ModelScope,
) {
  case destination {
    Some(attempt) if attempt.id == original ->
      Error(create_problem(scope, AttemptConflict))
    _ -> Ok(destination)
  }
}

fn require_turn(entry, pending: Pending(services, output), shape: Shape) {
  case entry {
    Vacant(..) ->
      check_allowance(
        pending.key.scope,
        get_completed_turns(pending.step),
        shape.turns,
      )
    _ -> Ok(Nil)
  }
}

fn check_allowance(scope, completed, turns) {
  case completed >= turns {
    True -> Error(create_problem(scope, LimitReached(TurnLimit(turns))))
    False -> Ok(Nil)
  }
}

fn require_portable_request(
  pending: Pending(services, output),
  request: ModelRequest,
) {
  case #(request.state, request.output) == #(None, pending.request.output) {
    True -> Ok(Nil)
    False -> Error(create_problem(pending.key.scope, ModelStepMismatch))
  }
}

fn recover_switch(
  pending: Pending(services, output),
  destination: ModelAttempt,
  outcome,
) {
  case outcome {
    None -> Ok(Reconcile(destination.id))
    Some(ModelReceived(_, receipt)) ->
      apply_recovered_receipt(pending, destination, receipt)
    Some(failed) -> Ok(Stopped(destination.id, failed))
  }
}

fn run_controlled_step(work) {
  let #(state, load, scope, settings, shape) = work
  run_managed_step(state, load, scope:, settings:, shape:)
}

fn apply_recovered_receipt(
  pending: Pending(services, output),
  destination: ModelAttempt,
  receipt,
) {
  let request = destination.request
  use Nil <- try(validate_receipt(pending.key, request, receipt))
  let work =
    ModelWork(
      request.model,
      request.instructions,
      request.tools,
      request.messages,
      request.output,
    )
  let reply = create_fallback_reply(pending.step, work, receipt.response)
  use next <- try(apply_reply(pending.state, reply))
  Ok(Advanced(destination.id, next))
}

fn build_request(
  work: ModelWork,
  scope: ModelScope,
  settings: RequestSettings,
) -> ModelRequest {
  ModelRequest(
    reference: scope.reference,
    model: work.model,
    instructions: work.instructions,
    tools: work.tools,
    messages: work.messages,
    output: work.output,
    effort: settings.effort,
    max_output_tokens: settings.max_output_tokens,
    cache: settings.cache,
    context: settings.context,
    state: settings.state,
    cache_key: settings.cache_key,
  )
}

fn route_entry(
  pending: Pending(services, output),
  entry: ModelEntry(turn, budget),
) -> Progress(services, output, budget) {
  case entry {
    Vacant(id, provider, admission, events) ->
      handle_attempt(
        pending,
        id,
        run_attempt(
          ModelAttempt(id, pending.request),
          provider,
          admission,
          events:,
        ),
      )
    Started(key, attempt) -> recover_from_start(pending, key, attempt)
    Settled(key, attempt, outcome) ->
      recover_from_finish(pending, key, attempt, outcome)
    MissingBody -> Error(create_problem(pending.key.scope, ContentRemoved))
  }
}

fn handle_attempt(
  pending: Pending(services, output),
  id: AttemptId,
  result: AttemptResult(budget),
) -> Progress(services, output, budget) {
  case result {
    NotAdmitted(reason) -> Error(reason)
    Unreconciled(outcome, reason) -> Ok(Unconfirmed(id, outcome, reason))
    Recorded(outcome) -> apply_outcome(pending, id, outcome)
  }
}

fn recover_from_start(
  pending: Pending(services, output),
  key: ModelKey,
  attempt: ModelAttempt,
) -> Progress(services, output, budget) {
  use _ <- try(validate_record(pending, key, attempt))
  Ok(Reconcile(attempt.id))
}

fn recover_from_finish(
  pending: Pending(services, output),
  key: ModelKey,
  attempt: ModelAttempt,
  outcome: AttemptOutcome(budget),
) -> Progress(services, output, budget) {
  use _ <- try(validate_record(pending, key, attempt))
  apply_outcome(pending, attempt.id, outcome)
}

fn validate_record(
  pending: Pending(services, output),
  key: ModelKey,
  attempt: ModelAttempt,
) -> Result(Nil, Error(AgentError)) {
  case #(key, attempt.request) == #(pending.key, pending.request) {
    True -> Ok(Nil)
    False -> Error(create_problem(pending.key.scope, ModelStepMismatch))
  }
}

fn apply_outcome(
  pending: Pending(services, output),
  id: AttemptId,
  outcome: AttemptOutcome(budget),
) -> Progress(services, output, budget) {
  case outcome {
    ModelReceived(_, receipt) -> apply_receipt(pending, id, receipt)
    BudgetRefused(_) | ModelFailed(..) -> Ok(Stopped(id, outcome))
  }
}

fn apply_receipt(
  pending: Pending(services, output),
  id: AttemptId,
  receipt: ModelReceipt,
) -> Progress(services, output, budget) {
  use _ <- try(validate_receipt(pending.key, pending.request, receipt))
  let reply = create_reply(pending.step, result: Ok(receipt.response))
  use next <- try(apply_reply(pending.state, reply))
  Ok(Advanced(id, next))
}

fn validate_receipt(
  key: ModelKey,
  request: ModelRequest,
  receipt: ModelReceipt,
) -> Result(Nil, Error(AgentError)) {
  case match_receipt(request, receipt) {
    True -> Ok(Nil)
    False -> Error(create_problem(key.scope, ModelStepMismatch))
  }
}

fn create_problem(scope: ModelScope, reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(Some(scope.run), None, reason))
}

fn handle_result(
  task: TaskResult(Progress(services, output, budget)),
  scope: ModelScope,
) -> Progress(services, output, budget) {
  case task {
    Delivered(result) -> result
    Interrupted -> Error(create_problem(scope, ModelTaskInterrupted))
    TaskFailed -> Error(create_problem(scope, ModelTaskFailed))
  }
}

fn run_step(
  work: #(
    State(services, output),
    fn(ModelKey) -> Result(ModelEntry(turn, budget), Error(AgentError)),
    ModelScope,
    RequestSettings,
  ),
) -> Progress(services, output, budget) {
  let #(state, load, scope, settings) = work
  run_model_step(state, load, scope:, settings:)
}

fn handle_started(
  started: Subject(ModelTask),
  handle: #(Pid, Reference),
) -> Nil {
  send(started, ModelTask(handle))
}

@external(erlang, "dream_agent_model_task_ffi", "run")
fn run_worker(
  input: a,
  execute: fn(a) -> b,
  started: Subject(ModelTask),
  publish: fn(Subject(ModelTask), #(Pid, Reference)) -> Nil,
) -> TaskResult(b)

@external(erlang, "dream_agent_model_task_ffi", "stop")
fn stop_worker(handle: #(Pid, Reference)) -> Nil
