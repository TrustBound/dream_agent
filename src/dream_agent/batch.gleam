//// Drive one prepared tool batch. The harness resolves the pinned tools,
//// binds actions and supplies trusted admission and journal transactions.
//// No provider call ID doubles as a business identity or permission.

import dream_access.{type Approval, type Verdict, Allow, Ask, Deny}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{InvalidReadCapacity}
import dream_agent/identity.{type RunId}
import dream_agent/outcome.{
  type Reason, ConfigInvalid, ToolBindingMismatch, ToolRunnerFailed,
}
import dream_agent/provider.{type ToolDefinition}
import dream_agent/tool.{
  type Prepared, type Tool, type ToolCall, type ToolContract, type ToolOutput,
  type ToolReply, build_call, get_contract, get_definition, get_memory,
  run_prepared,
}
import dream_agent/turn.{
  type StepRequest, type ToolBatch, type ToolBatchResult, type ToolProposal,
  get_request_input,
}
import dream_agent/worker.{
  type WorkerPolicy, type WorkerStop, get_termination, get_worker_words,
}
import dream_errors.{type Error}
import gleam/dynamic.{type Dynamic}
import gleam/erlang/process.{type Pid}
import gleam/json.{to_string}
import gleam/list.{contains, map}
import gleam/option.{type Option, None, Some}
import gleam/result.{map_error, try}

/// Supply a trusted registration and policy for the run. Lookup and binding
/// prepare proposals only. They must not execute tools or claim permission.
pub type Controls(services) {
  /// Resolve by the registered name. Bind the action separately for each
  /// proposal. On Allow, admit must commit an authorized start for the
  /// exact call under current ownership before returning. On Ask or Deny
  /// nothing is sent. Store must record the observed disposition, including
  /// refusals and pending reviews, before reporting success.
  Controls(
    run: RunId,
    memory: WorkerPolicy,
    resolve: fn(String) -> Result(Tool(services), Error(AgentError)),
    bind: fn(ToolProposal, ToolContract) -> Result(ToolCall, Error(AgentError)),
    admit: fn(ToolProposal, ToolCall, ToolContract) ->
      Result(Verdict, Error(AgentError)),
    store: fn(Observation) -> Result(Nil, Error(AgentError)),
  )
}

/// The result of an individual proposal. Keep failures and raw provider
/// inputs private. Project only authorized results into a ToolBatchResult.
pub type Disposition {
  /// The declaration, input, binding or admission failed before invocation.
  NotDispatched(error: Error(AgentError))
  /// The access policy refused the effective action.
  Refused(reason: String)
  /// Suspend this action pending the recorded review.
  NeedsReview(approval: Approval)
  /// Keep returned output, a question or the handler's typed failure.
  Answered(reply: ToolReply(ToolOutput))
  /// A worker ended without a reply. The action may have taken effect.
  OutcomeUnknown(cause: Dynamic)
  /// Preserve the effective budget and the uncertainty of any external effect.
  WorkerStopped(stop: WorkerStop)
}

/// The exact proposal and the binding when one was established.
pub type Observation {
  /// The call ID correlates the proposal, even if binding failed.
  Observation(
    proposal: ToolProposal,
    call: Option(ToolCall),
    disposition: Disposition,
  )
}

/// The store acknowledgement is independent from the handler's outcome.
pub type Record {
  /// The disposition is durable.
  Stored(observation: Observation)
  /// Recover the original attempt before considering any more work.
  Unconfirmed(observation: Observation, error: Error(AgentError))
  /// This proposal never started after a previous result failed to commit.
  Deferred(proposal: ToolProposal)
}

type BatchExit {
  Terminated(worker: Pid, words: Int)
  Crashed(reason: Dynamic)
}

type Job(services) {
  Invalid(proposal: ToolProposal, reason: Error(AgentError))
  Bound(
    proposal: ToolProposal,
    call: ToolCall,
    contract: ToolContract,
    prepared: Prepared(services),
  )
}

type Context(services) {
  Context(controls: Controls(services), services: services)
}

/// Drive the proposals of one pending tool step in their original order.
/// Read capacity is explicit and must be positive. Adjacent reads can run
/// together. Writes run alone after prior results have been recorded.
/// The caller decides how to reconcile uncertain or unconfirmed work.
///
/// ### Drive one protected batch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/tool_batch.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/batch.{type Controls, type Record, run_batch}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/turn.{type StepRequest, type ToolBatch, type ToolBatchResult}
/// import dream_errors.{type Error}
///
/// pub fn tool_batch(
///   request: StepRequest(ToolBatch, ToolBatchResult),
///   controls: Controls(services),
///   services: services,
///   read_capacity capacity: Int,
/// ) -> Result(List(Record), Error(AgentError)) {
///   run_batch(request, controls, services, read_capacity: capacity)
/// }
/// ```
pub fn run_batch(
  request: StepRequest(ToolBatch, ToolBatchResult),
  controls: Controls(services),
  services: services,
  read_capacity capacity: Int,
) -> Result(List(Record), Error(AgentError)) {
  use Nil <- try(validate_capacity(capacity, controls.run))
  let work = get_request_input(request)
  let jobs = map(work.proposals, build_job(_, work.tools, controls))
  run_jobs(
    jobs,
    capacity,
    Context(controls, services),
    run_job,
    store_result,
    create_deferred,
  )
  |> map_error(create_runner_error(controls.run, _))
}

fn validate_capacity(
  capacity: Int,
  run: RunId,
) -> Result(Nil, Error(AgentError)) {
  case capacity > 0 {
    True -> Ok(Nil)
    False ->
      Error(create_problem(run, ConfigInvalid(InvalidReadCapacity(capacity))))
  }
}

fn build_job(
  proposal: ToolProposal,
  tools: List(ToolDefinition),
  controls: Controls(services),
) -> #(Bool, Int, Job(services)) {
  case build_invocation(proposal, tools, controls) {
    Error(reason) -> #(
      False,
      get_worker_words(controls.memory, None),
      Invalid(proposal, reason),
    )
    Ok(#(call, contract, prepared, words)) -> #(
      contract.read_only,
      words,
      Bound(proposal, call, contract, prepared),
    )
  }
}

fn build_invocation(
  proposal: ToolProposal,
  tools: List(ToolDefinition),
  controls: Controls(services),
) -> Result(
  #(ToolCall, ToolContract, Prepared(services), Int),
  Error(AgentError),
) {
  use tool <- try(controls.resolve(proposal.name))
  use definition <- try(get_definition(tool))
  use Nil <- try(validate_declaration(definition, proposal, tools, controls.run))
  use prepared <- try(build_call(tool, arguments: to_string(proposal.arguments)))
  let contract = get_contract(tool)
  use call <- try(controls.bind(proposal, contract))
  use Nil <- try(validate_binding(proposal, call, controls.run))
  Ok(#(
    call,
    contract,
    prepared,
    get_worker_words(controls.memory, get_memory(tool)),
  ))
}

fn validate_declaration(
  definition: ToolDefinition,
  proposal: ToolProposal,
  tools: List(ToolDefinition),
  run: RunId,
) -> Result(Nil, Error(AgentError)) {
  case definition.name == proposal.name, contains(tools, definition) {
    True, True -> Ok(Nil)
    _, _ -> Error(create_problem(run, ToolBindingMismatch))
  }
}

fn validate_binding(
  proposal: ToolProposal,
  call: ToolCall,
  run: RunId,
) -> Result(Nil, Error(AgentError)) {
  case #(call.call_id, call.run_id) == #(proposal.call_id, run) {
    True -> Ok(Nil)
    False -> Error(create_problem(run, ToolBindingMismatch))
  }
}

fn run_job(job: Job(services), context: Context(services)) -> Disposition {
  case job {
    Invalid(_, reason) -> NotDispatched(reason)
    Bound(proposal, call, contract, prepared) ->
      apply_verdict(
        context.controls.admit(proposal, call, contract),
        prepared,
        call,
        context.services,
      )
  }
}

fn apply_verdict(
  decision: Result(Verdict, Error(AgentError)),
  prepared: Prepared(services),
  call: ToolCall,
  services: services,
) -> Disposition {
  case decision {
    Error(reason) -> NotDispatched(reason)
    Ok(Deny(reason)) -> Refused(reason)
    Ok(Ask(approval)) -> NeedsReview(approval)
    Ok(Allow) -> Answered(run_prepared(prepared, call, services))
  }
}

fn store_result(
  job: Job(services),
  result: Result(Disposition, BatchExit),
  context: Context(services),
) -> #(Bool, Record) {
  let observation =
    create_observation(
      job,
      result_to_disposition(result, context.controls.memory),
    )
  case context.controls.store(observation) {
    Ok(Nil) -> #(True, Stored(observation))
    Error(reason) -> #(False, Unconfirmed(observation, reason))
  }
}

fn result_to_disposition(
  result: Result(Disposition, BatchExit),
  policy: WorkerPolicy,
) -> Disposition {
  case result {
    Ok(disposition) -> disposition
    Error(Crashed(reason)) -> OutcomeUnknown(reason)
    Error(Terminated(worker, words)) ->
      WorkerStopped(get_termination(policy, worker, words))
  }
}

fn create_observation(
  job: Job(services),
  disposition: Disposition,
) -> Observation {
  case job {
    Invalid(proposal, _) -> Observation(proposal, None, disposition)
    Bound(proposal, call, _, _) ->
      Observation(proposal, Some(call), disposition)
  }
}

fn create_deferred(job: Job(services)) -> Record {
  Deferred(job.proposal)
}

fn create_problem(run: RunId, reason: Reason) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(Some(run), None, reason))
}

fn create_runner_error(run: RunId, reason: Dynamic) -> Error(AgentError) {
  create_problem(run, ToolRunnerFailed(reason))
}

// Isolate the linked workers from the caller's own mailbox and exit flags.
@external(erlang, "dream_agent_batch_ffi", "run")
fn run_jobs(
  jobs: List(#(Bool, Int, job)),
  capacity: Int,
  context: context,
  execute: fn(job, context) -> value,
  store: fn(job, Result(value, BatchExit), context) -> #(Bool, record),
  defer: fn(job) -> record,
) -> Result(List(record), Dynamic)
