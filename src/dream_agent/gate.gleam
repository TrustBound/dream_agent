//// Share one provider gate per non-secret quota identity in a local runtime.
//// Capacity comes from the allowance owner. Callers never implement their own
//// retry timers. Use monotonic milliseconds for turns and wall time for HTTP observations.

import dream_agent/action.{type AttemptId}
import dream_agent/error.{type AgentError}
import dream_agent/failure.{type ProviderFailure, RateLimited}
import dream_agent/internal/provider/headers.{parse_headers}
import dream_agent/internal/provider/problem.{create_error}
import dream_agent/internal/provider/rotation.{
  type Rotation, add_waiter, create_rotation, get_next, remove_waiter,
}
import dream_agent/outcome.{
  ProviderFailed, ProviderGateMissing, ProviderGateStopped, ProviderTurnClosed,
}
import dream_agent/provider.{
  type AttemptOutcome, type ModelResponse, type RateReport, type RateSource,
  type StatedRates, BudgetRefused, ConsultGate, ModelFailed, ModelResponse,
}
import dream_errors.{type Error, get_cause}
import dream_uuid.{type Uuid, to_string}
import gleam/dict.{type Dict, delete, get, insert, new, values}
import gleam/erlang/process.{
  type Down, type Monitor, type Pid, type Selector, type Subject,
  demonitor_process, monitor, new_selector, new_subject, receive_forever, select,
  select_monitors, select_specific_monitor, selector_receive_forever, self, send,
  spawn,
}
import gleam/function.{identity}
import gleam/list.{each}
import gleam/option.{type Option, None, Some, or}
import gleam/result.{try}
import gleam/set.{fold, from_list}
import gleam/time/timestamp.{type Timestamp}

/// Bind this to the provider account or quota pool, never to a credential.
pub type ProviderKey {
  /// Reuse the same identity for every adapter that spends this allowance.
  ProviderKey(Uuid)
}

/// Messages for the local allowance owner, free of prompts and credentials.
pub type Signal {
  /// Use stated settings even when the provider has no remaining counters.
  RatesReceived(key: ProviderKey, report: RateReport)
  /// A caller joined the queue. Offer capacity only when available.
  TurnRequested(key: ProviderKey, attempt: AttemptId)
  /// The budget refused the call before dispatch.
  TurnReturned(key: ProviderKey, attempt: AttemptId)
  /// Wake the allowance owner at this absolute monotonic time.
  PauseUntil(key: ProviderKey, milliseconds: Int)
}

/// Only a grant consumes an offered opportunity.
pub type Allocation {
  /// The caller can now perform budget admission.
  Granted(attempt: AttemptId)
  /// No one is waiting.
  Idle
  /// The shared pause is still in effect. Do not start another timer.
  Paused(until_milliseconds: Int)
}

/// The local runtime owns this directory and the lifetime of its gates.
pub opaque type Gates {
  /// Look up each registered key in the same directory.
  Gates(entries: Dict(ProviderKey, Gate))
}

/// A single process serializes grants and feedback for this key.
pub opaque type Gate {
  /// Commands are private to the gate.
  Gate(pid: Pid, inbox: Subject(Command), key: ProviderKey)
}

/// A grant belongs to its issuing gate until completion or caller exit.
pub opaque type Turn {
  /// The reference is unique even if an attempt ID is reused.
  Turn(gate: Gate, reference: Monitor)
}

type Command {
  Observe(RateReport, Subject(Result(RateReport, Error(AgentError))))
  Request(
    organization: String,
    attempt: AttemptId,
    caller: Pid,
    reply: Subject(Result(Monitor, Error(AgentError))),
  )
  Offer(Int, Subject(Result(Allocation, Error(AgentError))))
  Finish(Monitor, Feedback, Subject(Result(Nil, Error(AgentError))))
  Exited(Down)
  Stop
}

type Feedback {
  Unused
  Until(Int)
  Finished
}

type Waiter {
  Waiter(
    reference: Monitor,
    attempt: AttemptId,
    reply: Subject(Result(Monitor, Error(AgentError))),
  )
}

type State {
  State(
    key: ProviderKey,
    signals: Subject(Signal),
    owner: Monitor,
    rotation: Rotation(Waiter),
    waiting: Dict(Monitor, String),
    active: Dict(Monitor, AttemptId),
    paused: Option(Int),
  )
}

/// Start once per local runtime. Repeated keys share a process. Keep the
/// owner alive for the lifetime of the gates.
///
/// ### Share a provider identity across callers <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/turn_directory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/gate.{
///   type Gate, type Gates, type ProviderKey, type Signal, find_gate, start_gates,
/// }
/// import dream_errors.{type Error}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn turn_directory(
///   keys: List(ProviderKey),
///   key: ProviderKey,
///   signals: Subject(Signal),
/// ) -> #(Gates, Result(Gate, Error(AgentError))) {
///   let gates = start_gates(keys, signals: signals)
///   #(gates, find_gate(key, gates))
/// }
/// ```
pub fn start_gates(
  keys: List(ProviderKey),
  signals signals: Subject(Signal),
) -> Gates {
  // Set traversal supplies one distinct key at a time.
  Gates(
    fold(from_list(keys), new(), fn(entries, key) {
      add_gate(entries, key, signals)
    }),
  )
}

/// Resolve an explicitly registered allowance.
///
/// ### Share a provider identity across callers <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/turn_directory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/gate.{
///   type Gate, type Gates, type ProviderKey, type Signal, find_gate, start_gates,
/// }
/// import dream_errors.{type Error}
/// import gleam/erlang/process.{type Subject}
///
/// pub fn turn_directory(
///   keys: List(ProviderKey),
///   key: ProviderKey,
///   signals: Subject(Signal),
/// ) -> #(Gates, Result(Gate, Error(AgentError))) {
///   let gates = start_gates(keys, signals: signals)
///   #(gates, find_gate(key, gates))
/// }
/// ```
pub fn find_gate(
  key: ProviderKey,
  gates: Gates,
) -> Result(Gate, Error(AgentError)) {
  case get(gates.entries, key) {
    Ok(gate) -> Ok(gate)
    Error(Nil) -> Error(create_error(ProviderGateMissing))
  }
}

/// Join the organization's FIFO and wait for a grant or gate exit.
/// The allowance owner must run independently of the waiting caller.
///
/// ### Connect the gate to provider admission <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/turn_admission.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/gate.{type Gate, type Turn, handle_outcome, require_turn}
/// import dream_agent/provider.{
///   type Admission, type BudgetEntry, type ModelAttempt, Admission,
/// }
/// import dream_errors.{type Error}
///
/// pub fn turn_admission(
///   gate: Gate,
///   organization: String,
///   now: fn() -> Int,
///   admit: fn(ModelAttempt, Turn) ->
///     Result(List(BudgetEntry(budget)), Error(AgentError)),
/// ) -> Admission(Turn, budget) {
///   Admission(
///     enter: fn(attempt) {
///       require_turn(attempt.id, gate, organization: organization)
///     },
///     admit: admit,
///     finish: fn(_attempt, turn, outcome) {
///       handle_outcome(turn, outcome, observed_milliseconds: now())
///     },
///   )
/// }
/// ```
pub fn require_turn(
  attempt: AttemptId,
  gate: Gate,
  organization organization: String,
) -> Result(Turn, Error(AgentError)) {
  let reply = new_subject()
  use reference <- try(run_command(
    gate,
    reply,
    Request(organization, attempt, self(), reply),
  ))
  Ok(Turn(gate, reference))
}

/// Offer a turn when capacity is available or a scheduled pause has elapsed.
/// Check the grant before debiting the allowance. A stale wake cannot open
/// the gate before the current deadline.
///
/// ### Offer capacity to the next organization <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/offer_turn.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/gate.{type Allocation, type Gate, apply_capacity}
/// import dream_errors.{type Error}
///
/// pub fn offer_turn(
///   gate: Gate,
///   now: Int,
/// ) -> Result(Allocation, Error(AgentError)) {
///   apply_capacity(gate, now_milliseconds: now)
/// }
/// ```
pub fn apply_capacity(
  gate: Gate,
  now_milliseconds now: Int,
) -> Result(Allocation, Error(AgentError)) {
  let reply = new_subject()
  run_command(gate, reply, Offer(now, reply))
}

/// Close this turn exactly once. Take the timestamp when the response
/// arrives. The gate never resubmits the request.
///
/// ### Connect the gate to provider admission <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/turn_admission.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/gate.{type Gate, type Turn, handle_outcome, require_turn}
/// import dream_agent/provider.{
///   type Admission, type BudgetEntry, type ModelAttempt, Admission,
/// }
/// import dream_errors.{type Error}
///
/// pub fn turn_admission(
///   gate: Gate,
///   organization: String,
///   now: fn() -> Int,
///   admit: fn(ModelAttempt, Turn) ->
///     Result(List(BudgetEntry(budget)), Error(AgentError)),
/// ) -> Admission(Turn, budget) {
///   Admission(
///     enter: fn(attempt) {
///       require_turn(attempt.id, gate, organization: organization)
///     },
///     admit: admit,
///     finish: fn(_attempt, turn, outcome) {
///       handle_outcome(turn, outcome, observed_milliseconds: now())
///     },
///   )
/// }
/// ```
pub fn handle_outcome(
  turn: Turn,
  outcome: AttemptOutcome(budget),
  observed_milliseconds observed: Int,
) -> Result(Nil, Error(AgentError)) {
  handle_turn_feedback(turn, get_feedback(outcome, observed))
}

/// Release the same provider turn for a dispatched embedding call.
@internal
pub fn handle_embedding_outcome(
  turn: Turn,
  result: Result(value, Error(AgentError)),
  observed: Int,
) -> Result(Nil, Error(AgentError)) {
  case result {
    Ok(_) -> handle_turn_feedback(turn, Finished)
    Error(reason) ->
      handle_turn_feedback(turn, get_pause(get_cause(reason), observed))
  }
}

/// Stop all of this directory's gates and release waiting callers.
///
/// ### Release waiting model callers <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/close_directory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/gate.{type Gates, stop_gates}
///
/// pub fn close_directory(gates: Gates) -> Nil {
///   stop_gates(gates)
/// }
/// ```
pub fn stop_gates(gates: Gates) -> Nil {
  each(values(gates.entries), stop_gate)
}

/// Interpret an HTTP observation for the receiving gate. The allowance owner
/// receives a snapshot, never a reservation. Preserve the provider outcome
/// separately if header processing fails.
///
/// ### Report provider counters to the correct gate <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/observe_headers.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/gate.{type Gate, handle_headers}
/// import dream_agent/provider.{type RateReport, type RateSource, type StatedRates}
/// import dream_errors.{type Error}
/// import gleam/time/timestamp.{type Timestamp}
///
/// pub fn observe_headers(
///   headers: List(#(String, String)),
///   gate: Gate,
///   source: RateSource,
///   stated: StatedRates,
///   at: Timestamp,
/// ) -> Result(RateReport, Error(AgentError)) {
///   handle_headers(headers, gate, source: source, stated: stated, observed_at: at)
/// }
/// ```
pub fn handle_headers(
  headers: List(#(String, String)),
  gate: Gate,
  source source: RateSource,
  stated stated: StatedRates,
  observed_at observed: Timestamp,
) -> Result(RateReport, Error(AgentError)) {
  let ProviderKey(scope) = gate.key
  use report <- try(parse_headers(
    headers,
    source,
    to_string(scope),
    observed,
    stated,
  ))
  let reply = new_subject()
  run_command(gate, reply, Observe(report, reply))
}

/// Enrich a decoded adapter result from the same exchange. Retain any
/// existing observation or delay. Only a rate failure can carry Retry-After
/// into the gate's completion path.
///
/// ### Attach the snapshot without starting a retry <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/observed_response.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/gate.{apply_observation}
/// import dream_agent/provider.{type ModelResponse, type RateReport}
///
/// pub fn observed_response(
///   response: Result(ModelResponse, ProviderFailure),
///   report: RateReport,
/// ) -> Result(ModelResponse, ProviderFailure) {
///   apply_observation(response, report)
/// }
/// ```
pub fn apply_observation(
  response: Result(ModelResponse, ProviderFailure),
  report: RateReport,
) -> Result(ModelResponse, ProviderFailure) {
  case response {
    Ok(value) ->
      Ok(
        ModelResponse(
          ..value,
          rate_observation: or(value.rate_observation, report.observation),
        ),
      )
    Error(RateLimited(delay)) ->
      Error(RateLimited(or(delay, report.retry_after_milliseconds)))
    Error(reason) -> Error(reason)
  }
}

fn handle_turn_feedback(
  turn: Turn,
  feedback: Feedback,
) -> Result(Nil, Error(AgentError)) {
  let reply = new_subject()
  run_command(turn.gate, reply, Finish(turn.reference, feedback, reply))
}

fn add_gate(
  entries: Dict(ProviderKey, Gate),
  key: ProviderKey,
  signals: Subject(Signal),
) -> Dict(ProviderKey, Gate) {
  let owner = self()
  let ready = new_subject()
  // The child takes ownership of its command mailbox.
  let pid = spawn(fn() { start_gate(owner, ready, key, signals) })
  insert(entries, key, Gate(pid, receive_forever(ready), key))
}

fn stop_gate(gate: Gate) -> Nil {
  let selector =
    new_selector() |> select_specific_monitor(monitor(gate.pid), identity)
  send(gate.inbox, Stop)
  let _stopped = selector_receive_forever(selector)
  Nil
}

fn run_command(
  gate: Gate,
  reply: Subject(Result(value, Error(AgentError))),
  command: Command,
) -> Result(value, Error(AgentError)) {
  let watcher = monitor(gate.pid)
  let selector =
    new_selector()
    |> select(reply)
    |> select_specific_monitor(watcher, handle_exit)
  send(gate.inbox, command)
  let result = selector_receive_forever(selector)
  demonitor_process(watcher)
  result
}

fn handle_exit(_down: Down) -> Result(value, Error(AgentError)) {
  Error(create_error(ProviderGateStopped))
}

fn start_gate(
  owner: Pid,
  ready: Subject(Subject(Command)),
  key: ProviderKey,
  signals: Subject(Signal),
) -> Nil {
  let inbox = new_subject()
  let selector = new_selector() |> select(inbox) |> select_monitors(Exited)
  let state =
    State(key, signals, monitor(owner), create_rotation(), new(), new(), None)
  send(ready, inbox)
  run_gate(selector, state)
}

fn run_gate(selector: Selector(Command), state: State) -> Nil {
  case selector_receive_forever(selector) {
    Stop -> Nil
    Exited(down) if down.monitor == state.owner -> Nil
    Exited(down) -> run_gate(selector, remove_caller(state, down.monitor))
    Request(organization, attempt, caller, reply) ->
      run_gate(
        selector,
        add_request(
          state,
          organization,
          Waiter(monitor(caller), attempt, reply),
        ),
      )
    Observe(report, reply) ->
      run_gate(selector, handle_report(state, report, reply))
    Offer(now, reply) -> run_gate(selector, apply_offer(state, now, reply))
    Finish(reference, feedback, reply) ->
      run_gate(selector, handle_finish(state, reference, feedback, reply))
  }
}

fn handle_report(
  state: State,
  report: RateReport,
  reply: Subject(Result(RateReport, Error(AgentError))),
) -> State {
  send(state.signals, RatesReceived(state.key, report))
  send(reply, Ok(report))
  state
}

fn add_request(state: State, organization: String, waiter: Waiter) -> State {
  send(state.signals, TurnRequested(state.key, waiter.attempt))
  State(
    ..state,
    rotation: add_waiter(state.rotation, organization, waiter),
    waiting: insert(state.waiting, waiter.reference, organization),
  )
}

fn remove_caller(state: State, reference: Monitor) -> State {
  case get(state.waiting, reference) {
    Error(Nil) -> State(..state, active: delete(state.active, reference))
    Ok(organization) -> remove_request(state, organization, reference)
  }
}

fn remove_request(
  state: State,
  organization: String,
  reference: Monitor,
) -> State {
  // The queue filter matches only this monitor, even for a shared caller.
  let rotation =
    remove_waiter(state.rotation, organization, is_other_waiter(_, reference))
  State(..state, rotation: rotation, waiting: delete(state.waiting, reference))
}

fn is_other_waiter(waiter: Waiter, reference: Monitor) -> Bool {
  waiter.reference != reference
}

fn apply_offer(
  state: State,
  now: Int,
  reply: Subject(Result(Allocation, Error(AgentError))),
) -> State {
  let #(updated, allocation) = case state.paused {
    Some(until) if now < until -> #(state, Paused(until))
    _ -> apply_turn(State(..state, paused: None))
  }
  send(reply, Ok(allocation))
  updated
}

fn apply_turn(state: State) -> #(State, Allocation) {
  case get_next(state.rotation) {
    Error(Nil) -> #(state, Idle)
    Ok(#(waiter, rest)) -> start_turn(State(..state, rotation: rest), waiter)
  }
}

fn start_turn(state: State, waiter: Waiter) -> #(State, Allocation) {
  send(waiter.reply, Ok(waiter.reference))
  let active = insert(state.active, waiter.reference, waiter.attempt)
  #(
    State(
      ..state,
      active: active,
      waiting: delete(state.waiting, waiter.reference),
    ),
    Granted(waiter.attempt),
  )
}

fn handle_finish(
  state: State,
  reference: Monitor,
  feedback: Feedback,
  reply: Subject(Result(Nil, Error(AgentError))),
) -> State {
  let #(updated, result) = case get(state.active, reference) {
    Error(Nil) -> #(state, Error(create_error(ProviderTurnClosed)))
    Ok(attempt) -> #(
      apply_feedback(state, reference, attempt, feedback),
      Ok(Nil),
    )
  }
  send(reply, result)
  updated
}

fn apply_feedback(
  state: State,
  reference: Monitor,
  attempt: AttemptId,
  feedback: Feedback,
) -> State {
  demonitor_process(reference)
  let closed = State(..state, active: delete(state.active, reference))
  apply_report(closed, attempt, feedback)
}

fn apply_report(
  closed: State,
  attempt: AttemptId,
  feedback: Feedback,
) -> State {
  case feedback {
    Unused -> handle_unused(closed, attempt)
    Until(deadline) -> set_pause(closed, deadline)
    Finished -> closed
  }
}

fn handle_unused(state: State, attempt: AttemptId) -> State {
  send(state.signals, TurnReturned(state.key, attempt))
  state
}

fn set_pause(state: State, deadline: Int) -> State {
  case state.paused {
    Some(current) if current >= deadline -> state
    _ -> {
      send(state.signals, PauseUntil(state.key, deadline))
      State(..state, paused: Some(deadline))
    }
  }
}

fn get_feedback(outcome: AttemptOutcome(budget), observed: Int) -> Feedback {
  case outcome {
    BudgetRefused(_) -> Unused
    ModelFailed(_, error, ConsultGate) -> get_pause(get_cause(error), observed)
    _ -> Finished
  }
}

fn get_pause(error: AgentError, observed: Int) -> Feedback {
  case error.reason {
    ProviderFailed(_, RateLimited(Some(delay))) if delay > 0 ->
      Until(observed + delay)
    _ -> Finished
  }
}
