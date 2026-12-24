//// Typed workflow steps over a harness-owned journal and scheduler. The
//// journal admits a group under current authority and stores each result
//// separately. A worker may only resume the child previously admitted for
//// its position. No workflow code issues a second effect on replay.

import dream_agent/agent.{type AgentBinding, get_agent_ref}
import dream_agent/config.{
  type Definition, type Pin, type Registry, type StoredInput, type StoredOutput,
  Pin, StoredInput, deserialize_output, require_contract, require_definition,
  serialize_input,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  type WorkflowFailure, WorkflowChanged, WorkflowIncomplete,
  WorkflowResultMissing, WorkflowUnavailable,
}
import dream_agent/identity.{type RunId, RunId}
import dream_agent/internal/agent/stages.{type Routing, Destination}

import dream_agent/outcome.{WorkflowFailed}
import dream_agent/replay.{
  type Access, type Binding, type Content, Available, Finished, Removed,
  StageInvocation, UseRecorded, WorkflowInvocation, build_replay,
}
import dream_agent/subagent.{type Parent}
import dream_agent/turn.{type State, get_child}
import dream_errors.{type Error}
import dream_uuid.{to_string as uuid_to_string}
import gleam/json.{type Json, int, null, preprocessed_array, string, to_string}
import gleam/list.{first, index_map, map, reverse, strict_zip, try_fold, try_map}
import gleam/option.{None, Some}
import gleam/result.{map_error, try}
import gleam/set.{type Set, contains, insert, new}

/// The logical call within a particular run and version. Its identity
/// survives changes of owner. Include loop iterations in the supplied key.
pub type StepKey {
  /// The registered parent pin identifies the definition of the workflow.
  StepKey(organization: String, run: RunId, workflow: Pin, key: String)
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
  preprocessed_array([step_to_json(plan.step, is_stage(plan))]) |> to_string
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
    Single | Stage | Routed(..) -> null()
    Parallel(index) -> int(index)
  }
  preprocessed_array([
    step_to_json(call.step, is_positional(call.position)),
    position,
  ])
  |> to_string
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

fn create_stage_position(routing: Routing, key: String) -> Position {
  case routing {
    Destination(agent, version) -> Routed(Pin(agent, version), key <> "/choice")
    _ -> Stage
  }
}

fn is_positional(position: Position) -> Bool {
  case position {
    Stage | Routed(..) -> True
    Single | Parallel(_) -> False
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
  let child = Pin(get_agent_ref(target.binding), target.definition.version)
  use Nil <- try(require_definition(
    child,
    flow.registry,
    of: target.binding,
    definition: target.definition,
  ))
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
    False ->
      WorkflowInvocation(key.workflow.agent, key.workflow.version, key.key)
  }
}

fn load_progress(
  flow: Workflow(services),
  plan: Plan,
) -> Result(List(Progress), Error(AgentError)) {
  use snapshot <- try(flow.load(flow.parent, plan))
  let key = plan.step
  let binding = create_replay_binding(plan)
  let replay =
    build_replay(
      Finished(Available(snapshot)),
      pinned: binding,
      under: snapshot.access,
    )
  case replay {
    UseRecorded(saved) -> validate_plan(plan, saved)
    _ ->
      Error(workflow_error(key, WorkflowUnavailable(key.key, snapshot.access)))
  }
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
  let input = StoredInput(pending.agent, body)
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
    Parallel(_) -> flow.schedule([work], run_worker)
    _ -> run_worker(work)
  }
}

fn run_worker(work: Work) -> Result(Nil, Error(AgentError)) {
  let call = work.invocation
  use report <- try(work.runner.run(work.parent, call))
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
