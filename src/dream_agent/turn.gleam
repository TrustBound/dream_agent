//// Pure planning for a caller-driven harness. Pending work and model
//// responses are private. None of these values represents permission.

import dream_access.{type AgentRef, type AudienceAccess}

import dream_agent/agent.{
  type Agent, type ModelDefinition, format_input, get_path, parse_output,
  set_update_input, validate_agent, validate_content,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{type SchemaFault, InvalidCorrectionCount}
import dream_agent/guardrail.{InputText, OutputText}
import dream_agent/history.{type Origin, type Sourced, create_denial}
import dream_agent/identity.{type DefinitionVersion}
import dream_agent/internal/agent/contract.{type LocalContract, create_contract}
import dream_agent/internal/agent/stages.{
  type Batch, type Bound, type Branch, type Cursor, type DispatchInput,
  type JoinOrder, type Launch, type Link, type Prepared, type Receipt,
  type Requirement, type Routing, type Selected, type Sequence, type Target,
  Bound, ByCommit, ByPosition, Classifier, Cursor, Destination, Direct, Every,
  FromModel, Initial, Link, Linked, Minimum, ModelOnly, Publish, Receipt,
  Scatter, Selected, Send, Target, build_deliveries, create_cursor,
  input_to_json,
}
import dream_agent/memory.{type Memory, type Search, item_to_text, load_items}
import dream_agent/message.{
  type AssistantPart, type Message, type ToolResult, AssistantMessage,
  AssistantText, Cancelled, OutcomeUnknown, ToolResult, ToolResultMessage,
  ToolUse, UserMessage, UserText,
}
import dream_agent/outcome.{
  type Outcome, type ReplyMismatch, AnswerInvalid, ConfigInvalid,
  IncompatibleAnswer, InvalidStepReply, InvalidToolResults, OutputInvalid,
  WrongBranch, WrongExecution, WrongStep,
}
import dream_agent/provider.{
  type InstructionBlock, type Model, type ModelResponse, type ToolDefinition,
  EndOfTurn, StableInstructions, ToolUseRequested,
}
import dream_agent/schema.{type Schema, parse_input, schema_to_json}
import dream_agent/topic.{type MessageId, type Publication, type Topic}
import dream_errors.{type Error, Invalid}
import gleam/dict.{type Dict, delete, from_list, get}
import gleam/erlang/reference.{type Reference, new}
import gleam/function.{identity}
import gleam/int.{to_string as int_to_string}
import gleam/json.{type Json, to_string}
import gleam/list.{
  append, filter_map, index_map, length, map, reverse, strict_zip, try_fold,
  try_map, unique,
}
import gleam/option.{type Option, None, Some}
import gleam/result.{map as map_result, map_error, try}
import gleam/string.{concat, join}

/// A pure association. It contains no cached results or reader credentials.
pub opaque type Recall(services, input, output, item) {
  /// Bind the exact definition and collection.
  Recall(agent: Agent(services, input, output), memory: Memory(services, item))
}

/// Choose how a checked turn handles an answer that fails schema validation.
pub type CorrectionPolicy {
  /// Validate the original answer without requesting another one.
  NoCorrections
  /// Permit a positive number of additional answers using private feedback.
  AllowCorrections(
    count: Int,
    feedback: fn(SchemaFault) -> Result(String, Error(AgentError)),
  )
}

/// A private turn with an explicit allowance for schema corrections.
pub opaque type CheckedTurn(services, output) {
  /// Carry the same policy through tool observations and corrected answers.
  CheckedTurn(
    state: State(services, output),
    corrections: CorrectionPolicy,
    rejected: Int,
  )
}

/// An updated turn or a terminal failure with private diagnostics.
pub type CheckedStep(services, output) {
  /// Inspect the next plan, including any successfully typed output.
  NextTurn(turn: CheckedTurn(services, output))
  /// Persist only the outcome in public execution status.
  InvalidOutput(outcome: Outcome, fault: SchemaFault)
}

/// An immutable local snapshot. The caller owns execution and persistence.
pub opaque type State(services, output) {
  /// Planning reads an already prepared value and performs no effects.
  Pending(Turn(output))
  /// Keep the step key, definition and output reader together.
  Stage(StepRequest(StageWork, StageResult), Reader(output))
  /// Retain the original join independently of the child result order.
  Gathering(
    StepRequest(ParallelWork, List(BranchAnswer)),
    Cursor(output),
    Option(LocalContract),
  )
  /// Resume from the preceding result only after the journal confirms delivery.
  Publishing(
    StepRequest(PublicationWork, MessageId),
    Cursor(output),
    Receipt,
    Option(LocalContract),
  )
  /// Hold the typed model response until all its posts have committed.
  Posting(
    StepRequest(PublicationWork, MessageId),
    List(Prepared),
    Response(output),
    Int,
  )
  /// The answer reader is independent of any permission or reviewer policy.
  CollectInput(StepRequest(InputRequest, InputAnswer), Schema(output))
  /// Retain the original configuration error for inspection.
  Unprepared(reason: Error(AgentError))
  /// A completed turn no longer retains the definition.
  Complete(value: output)
}

/// A request couples its work with the only type of answer it accepts.
pub opaque type StepRequest(work, answer) {
  /// Keep the answer encoder in memory, outside the portable reply.
  StepRequest(work: work, binding: Binding, encode: fn(answer) -> Observation)
}

/// Coordinates that survive reconstruction of a turn.
pub type StepPosition {
  /// Only a local request can bind a reply to the current branch.
  StepPosition(execution: String, position: Int)
}

/// The next unit of work, or the typed final value.
pub type Plan(output) {
  /// Request a model response. The harness selects the provider settings.
  NeedModel(StepRequest(ModelWork, ModelResponse))
  /// Resolve each proposal to an authorized action or supply a refusal.
  NeedTools(StepRequest(ToolBatch, ToolBatchResult))
  /// Apply a named operation under a versioned codec.
  NeedStage(StepRequest(StageWork, StageResult))
  /// Read the private assignments with workflow.get_parallel_stage.
  NeedParallel(StepRequest(ParallelWork, List(BranchAnswer)))
  /// Authorize and journal the exact publication before replying.
  NeedPublication(StepRequest(PublicationWork, MessageId))
  /// Collect data independently from any approval.
  NeedInput(StepRequest(InputRequest, InputAnswer))
  /// Execution produced a typed value. The evaluator still owns the goal.
  Produced(output)
}

/// Model-facing context. The driver supplies credentials, budgets and settings.
pub type ModelWork {
  /// Messages and tools retain their declared order.
  ModelWork(
    model: Model,
    instructions: List(InstructionBlock),
    tools: List(ToolDefinition),
    messages: List(Message),
    output: Option(Json),
  )
}

/// An untrusted proposal. A provider call ID only correlates a result.
pub type ToolProposal {
  /// The harness binds the business action independently before dispatch.
  ToolProposal(call_id: String, name: String, arguments: Json)
}

/// Pending tool calls and the known declarations.
pub type ToolBatch {
  /// The driver controls scheduling and authorization of each invocation.
  ToolBatch(proposals: List(ToolProposal), tools: List(ToolDefinition))
}

/// Outcomes for a batch, including any refused or uncertain operations.
pub type ToolBatchResult {
  /// Associate each result with its proposal using its call ID and name.
  ToolBatchResult(results: List(ToolResult))
}

/// Authorized evidence for one proposal in a cancelled tool batch.
pub type Interruption {
  /// Retain the recorded outcome and all permitted result parts.
  RecordedResult(result: ToolResult)
  /// The driver has confirmed that the tool never started.
  NotDispatched(call_id: String, name: String, by: String, reason: String)
  /// Dispatch may have occurred and no final receipt is available.
  UnconfirmedEffect(call_id: String, name: String)
}

/// A private named topic submission. Keep codecs out of the journal.
pub type PublicationWork {
  /// Supply the stable candidate identity from the protected plan.
  PublicationWork(key: String, build: fn(MessageId) -> Publication)
}

/// A named stage to be executed by the driver.
pub type StageWork {
  /// Resolve the operation and its codecs under the pinned definition.
  StageWork(
    definition: DefinitionVersion,
    key: String,
    operation: String,
    input: Json,
  )
}

/// A private ordered batch. Its input codecs run before the harness gets it.
pub opaque type ParallelWork {
  ParallelWork(key: String, batch: Batch)
}

/// Return one outcome per declared position, in order. A branch failure
/// is separate from a failure to retrieve a result.
pub type BranchAnswer {
  /// Use the original index, agent and definition even for a failed child.
  BranchAnswer(
    index: Int,
    agent: AgentRef,
    version: DefinitionVersion,
    result: Result(Json, Error(AgentError)),
  )
}

type Join {
  Join(parts: List(#(Int, String)), failures: List(Error(AgentError)))
}

/// The serialized output of the selected stage.
pub type StageResult {
  /// Check the definition and step before accepting the typed result.
  StageResult(definition: DefinitionVersion, key: String, value: Json)
}

/// A request for data from the harness.
pub type InputRequest {
  /// The schema describes the expected answer.
  InputRequest(question: String, schema: Json)
}

/// Data provided to an input step.
pub type InputAnswer {
  /// A value alone can never authorize a tool call.
  InputAnswer(value: Json)
}

/// A correlated answer or typed error. A reply contains no executable handler.
pub opaque type Reply {
  /// Only an existing request can produce this envelope.
  Reply(binding: Binding, result: Result(Observation, Error(AgentError)))
}

// A local request identity pins the exact prepared definition without copying
// executable callbacks or private prompt history into the reply.
type Binding {
  Binding(
    execution: String,
    position: Int,
    branch: Reference,
    completed_turns: Int,
  )
}

type Turn(output) {
  Turn(
    binding: Binding,
    work: ModelWork,
    proposals: List(ToolProposal),
    read: fn(String) -> Result(Response(output), Error(AgentError)),
  )
}

type Reader(output) {
  Standalone(Schema(output))
  Composed(
    target: Target,
    cursor: Cursor(output),
    parent: Option(LocalContract),
  )
}

type Response(output) {
  Posts(deliveries: List(Prepared), next: Response(output))
  Final(value: output, parent: Option(LocalContract))
  Dispatch(
    cursor: Cursor(output),
    input: DispatchInput,
    parent: Option(LocalContract),
  )
}

type Observation {
  ModelAnswer(ModelResponse)
  FallbackAnswer(ModelWork, ModelResponse)
  ToolAnswers(ToolBatchResult)
  StageAnswer(StageResult)
  BranchAnswers(List(BranchAnswer))
  Published(MessageId)
  SubmittedData(InputAnswer)
}

/// Prepare the initial request from a typed value and a distinct execution
/// reference. This calls the author's pure input formatter once. No runtime,
/// credentials, principal or application services are required.
///
/// ### Inspect the first plan without a runtime <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/first_plan.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/turn.{type Plan, create_state, get_plan}
/// import dream_errors.{type Error}
///
/// pub fn first_plan(
///   agent: Agent(services, input, output),
///   value: input,
///   reference reference: String,
/// ) -> Result(Plan(output), Error(AgentError)) {
///   create_state(agent, input: value, reference:) |> get_plan
/// }
/// ```
pub fn create_state(
  agent: Agent(services, input, output),
  input value: input,
  reference reference: String,
) -> State(services, output) {
  create_mapped_state(
    agent,
    input: value,
    reference: reference,
    transform: identity,
  )
}

/// Preserve the plan and transform only the successfully parsed final value.
/// Use a pure conversion when preparing a result for a storage boundary.
///
/// ### Project a typed turn result <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/mapped_turn.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent}
/// import dream_agent/turn.{type State, create_mapped_state}
/// import gleam/int.{to_string}
///
/// pub fn mapped_turn(
///   agent: Agent(services, Int, Int),
///   value: Int,
///   reference reference: String,
/// ) -> State(services, String) {
///   create_mapped_state(agent, input: value, reference:, transform: to_string)
/// }
/// ```
pub fn create_mapped_state(
  agent: Agent(services, input, output),
  input value: input,
  reference reference: String,
  transform transform: fn(output) -> mapped,
) -> State(services, mapped) {
  build_state(agent, value, create_request_binding(reference), transform, None)
}

/// Keep a projection tied to its exact local registry entry through every reply.
@internal
pub fn create_registered_state(
  agent: Agent(services, input, output),
  input value: input,
  reference reference: String,
  transform transform: fn(output) -> mapped,
  parent parent: LocalContract,
) -> State(services, mapped) {
  build_state(
    agent,
    value,
    create_request_binding(reference),
    transform,
    Some(parent),
  )
}

/// Prepare a standalone operation using the output schema registered for
/// this exact version and step. The harness owns that registration and
/// decides whether to invoke the operation.
///
/// ### Prepare a stage with its pinned answer type <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/order_stage.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/identity.{DefinitionVersion}
/// import dream_agent/schema.{string_schema}
/// import dream_agent/turn.{type State, StageWork, create_stage_state}
/// import gleam/json.{int}
///
/// pub fn order_stage(
///   order: Int,
///   reference reference: String,
/// ) -> State(Nil, String) {
///   let work =
///     StageWork(
///       DefinitionVersion("orders-v1"),
///       "lookup",
///       "order_status",
///       int(order),
///     )
///   create_stage_state(work, output: string_schema(), reference:)
/// }
/// ```
pub fn create_stage_state(
  work: StageWork,
  output schema: Schema(output),
  reference reference: String,
) -> State(services, output) {
  case schema_to_json(schema) {
    Error(reason) -> Unprepared(reason)
    Ok(_) ->
      Stage(
        StepRequest(work, create_request_binding(reference), StageAnswer),
        Standalone(schema),
      )
  }
}

/// Prepare a data question. Derive the displayed schema and the answer
/// reader from the same value. A returned value cannot approve an action.
///
/// ### Ask for data independently of approval <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/order_question.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/schema.{integer_schema}
/// import dream_agent/turn.{type State, create_input_state}
///
/// pub fn order_question(reference reference: String) -> State(Nil, Int) {
///   create_input_state(
///     question: "Which order?",
///     answer: integer_schema(),
///     reference:,
///   )
/// }
/// ```
pub fn create_input_state(
  question question: String,
  answer schema: Schema(output),
  reference reference: String,
) -> State(services, output) {
  case schema_to_json(schema) {
    Error(reason) -> Unprepared(reason)
    Ok(format) ->
      CollectInput(
        StepRequest(
          InputRequest(question, format),
          create_request_binding(reference),
          SubmittedData,
        ),
        schema,
      )
  }
}

/// Read the same pending work on every inspection of this state.
/// Invalid declarations preserve their typed cause.
///
/// ### Inspect the first plan without a runtime <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/first_plan.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/turn.{type Plan, create_state, get_plan}
/// import dream_errors.{type Error}
///
/// pub fn first_plan(
///   agent: Agent(services, input, output),
///   value: input,
///   reference reference: String,
/// ) -> Result(Plan(output), Error(AgentError)) {
///   create_state(agent, input: value, reference:) |> get_plan
/// }
/// ```
pub fn get_plan(
  state: State(services, output),
) -> Result(Plan(output), Error(AgentError)) {
  case state {
    Unprepared(reason) -> Error(reason)
    Pending(turn) -> Ok(get_pending_plan(turn))
    Stage(request, _) -> Ok(NeedStage(request))
    Gathering(request, ..) -> Ok(NeedParallel(request))
    Publishing(request, ..) | Posting(request, ..) ->
      Ok(NeedPublication(request))
    CollectInput(request, _) -> Ok(NeedInput(request))
    Complete(value) -> Ok(Produced(value))
  }
}

/// Read stable execution coordinates without exposing the local branch.
///
/// ### Read a stable step position <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/step_position.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/turn.{
///   type StepPosition, type StepRequest, get_request_position,
/// }
///
/// pub fn step_position(request: StepRequest(work, answer)) -> StepPosition {
///   get_request_position(request)
/// }
/// ```
pub fn get_request_position(
  request: StepRequest(work, answer),
) -> StepPosition {
  StepPosition(request.binding.execution, request.binding.position)
}

/// Inspect what the caller needs to resolve, without executing that work.
///
/// ### Read the proposed model work <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/inspect_work.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/provider.{type ModelResponse}
/// import dream_agent/turn.{type ModelWork, type StepRequest, get_request_input}
///
/// pub fn inspect_work(
///   request: StepRequest(ModelWork, ModelResponse),
/// ) -> ModelWork {
///   get_request_input(request)
/// }
/// ```
pub fn get_request_input(request: StepRequest(work, answer)) -> work {
  request.work
}

/// Bind a result to the request that elicited it. A tool batch cannot
/// answer a model request. Creating the reply never advances a state.
///
/// ### Bind an observed response to the request <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/model_answer.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/provider.{type ModelResponse}
/// import dream_agent/turn.{
///   type ModelWork, type Reply, type StepRequest, create_reply,
/// }
///
/// pub fn model_answer(
///   request: StepRequest(ModelWork, ModelResponse),
///   answer: ModelResponse,
/// ) -> Reply {
///   create_reply(request, result: Ok(answer))
/// }
/// ```
pub fn create_reply(
  request: StepRequest(work, answer),
  result result: Result(answer, Error(AgentError)),
) -> Reply {
  Reply(request.binding, map_result(result, request.encode))
}

/// Reconstruct the private reply to one interrupted batch. Resolve evidence
/// against the original actions under current authorization before calling.
/// Supply one observation per proposal. Missing evidence is not a cancellation.
/// This does not resume the run, invoke tools or grant authority.
///
/// ### Reconstruct a cancelled tool batch <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/interrupted_reply.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/turn.{
///   type Interruption, type Reply, type StepRequest, type ToolBatch,
///   type ToolBatchResult, create_interrupted_reply,
/// }
/// import dream_errors.{type Error}
///
/// pub fn interrupted_reply(
///   request: StepRequest(ToolBatch, ToolBatchResult),
///   evidence: List(Interruption),
/// ) -> Result(Reply, Error(AgentError)) {
///   create_interrupted_reply(request, evidence: evidence)
/// }
/// ```
pub fn create_interrupted_reply(
  request: StepRequest(ToolBatch, ToolBatchResult),
  evidence evidence: List(Interruption),
) -> Result(Reply, Error(AgentError)) {
  let results = map(evidence, interruption_to_result)
  use ordered <- try(validate_results(request.work.proposals, results))
  Ok(create_reply(request, result: Ok(ToolBatchResult(ordered))))
}

/// Apply one answer to its own pending state. A mismatched reply cannot
/// replace a typed failure or advance another turn. Keep the successor as
/// your current state and serialize concurrent submissions in the driver.
///
/// ### Inspect the successor after a reply <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/advance.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/turn.{
///   type Plan, type Reply, type State, apply_reply, get_plan,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn advance(
///   current: State(services, output),
///   reply: Reply,
/// ) -> Result(Plan(output), Error(AgentError)) {
///   use next <- try(apply_reply(current, reply))
///   get_plan(next)
/// }
/// ```
pub fn apply_reply(
  state: State(services, output),
  reply: Reply,
) -> Result(State(services, output), Error(AgentError)) {
  use expected <- try(require_binding(state))
  use _ <- try(validate_position(expected, reply.binding))
  route_reply(state, expected.branch == reply.binding.branch, reply.result)
}

/// Read the bound child identity from a composed stage. Use the definition
/// version on its work request. A free-standing operation has no bound child.
///
/// ### Read the bound child reference <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/stage_reference.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef}
/// import dream_agent/turn.{type State, get_stage_agent}
/// import gleam/option.{type Option}
///
/// pub fn stage_reference(state: State(services, output)) -> Option(AgentRef) {
///   get_stage_agent(state)
/// }
/// ```
pub fn get_stage_agent(state: State(services, output)) -> Option(AgentRef) {
  case state {
    Stage(_, Composed(target, _, _)) -> Some(target.agent)
    _ -> None
  }
}

/// Only the opaque state can establish the local definition behind a post.
@internal
pub fn get_publication(
  state: State(services, output),
) -> Result(
  #(LocalContract, StepRequest(PublicationWork, MessageId)),
  Error(AgentError),
) {
  case state {
    Publishing(request, _, _, Some(parent))
    | Posting(request, _, Final(_, Some(parent)), _)
    | Posting(request, _, Dispatch(_, _, Some(parent)), _) ->
      Ok(#(parent, request))
    _ -> Error(create_mismatch(WrongStep))
  }
}

/// Inspect the prepared group without transferring execution authority.
@internal
pub fn get_batch(work: ParallelWork) -> #(String, Batch) {
  #(work.key, work.batch)
}

/// Bind managed work to the original registered parent and execution.
@internal
pub fn get_managed_batch(
  state: State(services, output),
) -> Result(
  #(
    LocalContract,
    String,
    ParallelWork,
    fn(List(#(Int, String))) ->
      Result(State(services, output), Error(AgentError)),
  ),
  Error(AgentError),
) {
  case state {
    Gathering(request, cursor, Some(parent) as origin) ->
      // Resume only this exact cursor after the managed join has validated its results.
      Ok(
        #(parent, request.binding.execution, request.work, fn(parts) {
          apply_join(request, cursor, origin, parts)
        }),
      )
    _ -> Error(create_mismatch(WrongStep))
  }
}

/// Resolve a managed stage from the opaque state, never from an operation name.
@internal
pub fn get_child(
  state: State(services, output),
) -> Result(Bound(State(services, output)), Error(AgentError)) {
  case state {
    Stage(request, Composed(target, cursor, Some(parent) as origin)) ->
      // Save the same reader and position used by apply_reply with the pinned target.
      Ok(
        Bound(
          parent,
          target,
          request.work.key,
          request.work.input,
          request.binding.execution,
          fn(body) { apply_cursor(request, target, cursor, body, origin) },
        ),
      )
    _ -> Error(create_mismatch(WrongStep))
  }
}

/// Validate the original answer and require a positive count for corrections.
/// Feedback must be pure and return only text cleared for model input.
///
/// ### Check a reply with a correction policy <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/check_answer.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/turn.{
///   type CheckedStep, type CorrectionPolicy, type Plan, type Reply, type State,
///   apply_checked_reply, create_checked_turn, get_checked_plan,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn check_answer(
///   state: State(services, output),
///   corrections: CorrectionPolicy,
///   answer: fn(Plan(output)) -> Reply,
/// ) -> Result(CheckedStep(services, output), Error(AgentError)) {
///   use turn <- try(create_checked_turn(state, corrections:))
///   use plan <- try(get_checked_plan(turn))
///   apply_checked_reply(turn, answer(plan))
/// }
/// ```
pub fn create_checked_turn(
  state: State(services, output),
  corrections policy: CorrectionPolicy,
) -> Result(CheckedTurn(services, output), Error(AgentError)) {
  case policy {
    AllowCorrections(count, _) if count <= 0 ->
      Error(
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ConfigInvalid(InvalidCorrectionCount(count)),
        )),
      )
    _ -> Ok(CheckedTurn(state, policy, 0))
  }
}

/// Inspect the current plan without consuming a correction.
///
/// ### Check a reply with a correction policy <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/check_answer.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/turn.{
///   type CheckedStep, type CorrectionPolicy, type Plan, type Reply, type State,
///   apply_checked_reply, create_checked_turn, get_checked_plan,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn check_answer(
///   state: State(services, output),
///   corrections: CorrectionPolicy,
///   answer: fn(Plan(output)) -> Reply,
/// ) -> Result(CheckedStep(services, output), Error(AgentError)) {
///   use turn <- try(create_checked_turn(state, corrections:))
///   use plan <- try(get_checked_plan(turn))
///   apply_checked_reply(turn, answer(plan))
/// }
/// ```
pub fn get_checked_plan(
  turn: CheckedTurn(services, output),
) -> Result(Plan(output), Error(AgentError)) {
  get_plan(turn.state)
}

/// Apply a reply once. Only a schema fault in a returned model answer can
/// request another model call. The harness still authorizes every request.
///
/// ### Check a reply with a correction policy <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/check_answer.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/turn.{
///   type CheckedStep, type CorrectionPolicy, type Plan, type Reply, type State,
///   apply_checked_reply, create_checked_turn, get_checked_plan,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn check_answer(
///   state: State(services, output),
///   corrections: CorrectionPolicy,
///   answer: fn(Plan(output)) -> Reply,
/// ) -> Result(CheckedStep(services, output), Error(AgentError)) {
///   use turn <- try(create_checked_turn(state, corrections:))
///   use plan <- try(get_checked_plan(turn))
///   apply_checked_reply(turn, answer(plan))
/// }
/// ```
pub fn apply_checked_reply(
  turn: CheckedTurn(services, output),
  reply: Reply,
) -> Result(CheckedStep(services, output), Error(AgentError)) {
  case apply_reply(turn.state, reply) {
    Ok(next) -> Ok(NextTurn(CheckedTurn(..turn, state: next)))
    Error(problem) -> validate_correction(turn, reply, problem)
  }
}

/// Read the batch count retained by the original transition.
@internal
pub fn get_completed_turns(
  request: StepRequest(ModelWork, ModelResponse),
) -> Int {
  request.binding.completed_turns
}

/// Install the admitted destination input only with its validated response.
@internal
pub fn create_fallback_reply(
  request: StepRequest(ModelWork, ModelResponse),
  work: ModelWork,
  answer: ModelResponse,
) -> Reply {
  Reply(request.binding, Ok(FallbackAnswer(work, answer)))
}

/// Select a collection for a model agent.
///
/// ### Recall authorized notes <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recall_notes.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/agent.{type Agent}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Origin}
/// import dream_agent/memory.{type Memory, Search}
/// import dream_agent/turn.{type State, load_recalled_state, recall}
/// import dream_errors.{type Error}
///
/// pub fn recall_notes(
///   agent: Agent(services, String, output),
///   notes: Memory(services, item),
///   readers: AudienceAccess,
///   question: String,
///   reference: String,
/// ) -> Result(#(State(services, output), List(Origin)), Error(AgentError)) {
///   agent
///   |> recall(notes)
///   |> load_recalled_state(
///     input: question,
///     reference: reference,
///     search: Search(question),
///     for: readers,
///   )
/// }
/// ```
pub fn recall(
  agent: Agent(services, input, output),
  memory: Memory(services, item),
) -> Recall(services, input, output, item) {
  Recall(agent, memory)
}

/// Read once for this dispatch. Keep the ordered origins with the message
/// prefix and rebuild from fresh authority before any reuse.
///
/// ### Recall authorized notes <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/recall_notes.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AudienceAccess}
/// import dream_agent/agent.{type Agent}
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type Origin}
/// import dream_agent/memory.{type Memory, Search}
/// import dream_agent/turn.{type State, load_recalled_state, recall}
/// import dream_errors.{type Error}
///
/// pub fn recall_notes(
///   agent: Agent(services, String, output),
///   notes: Memory(services, item),
///   readers: AudienceAccess,
///   question: String,
///   reference: String,
/// ) -> Result(#(State(services, output), List(Origin)), Error(AgentError)) {
///   agent
///   |> recall(notes)
///   |> load_recalled_state(
///     input: question,
///     reference: reference,
///     search: Search(question),
///     for: readers,
///   )
/// }
/// ```
pub fn load_recalled_state(
  selection: Recall(services, input, output, item),
  input value: input,
  reference reference: String,
  search search: Search,
  for readers: AudienceAccess,
) -> Result(#(State(services, output), List(Origin)), Error(AgentError)) {
  let state = create_state(selection.agent, input: value, reference: reference)
  use turn <- try(require_pending_model(state))
  use rows <- try(load_items(selection.memory, search, readers))
  use messages <- try(try_map(rows, prepare_memory(selection, _)))
  let work =
    ModelWork(..turn.work, messages: append(messages, turn.work.messages))
  Ok(#(Pending(Turn(..turn, work: work)), map(rows, get_origin)))
}

fn require_pending_model(state) {
  case state {
    Unprepared(reason) -> Error(reason)
    Pending(turn) -> Ok(turn)
    _ -> Error(create_denial("Recall requires an initial model request"))
  }
}

fn get_origin(row: Sourced(item)) {
  row.origin
}

fn validate_correction(
  turn: CheckedTurn(services, output),
  reply: Reply,
  problem: Error(AgentError),
) -> Result(CheckedStep(services, output), Error(AgentError)) {
  case turn.state, reply.result, problem {
    Pending(model),
      Ok(ModelAnswer(_)),
      Invalid(_, AgentError(_, _, AnswerInvalid(fault)))
    -> build_correction(turn, model, fault)
    _, _, _ -> Error(problem)
  }
}

fn build_correction(
  turn: CheckedTurn(services, output),
  model: Turn(output),
  fault: SchemaFault,
) -> Result(CheckedStep(services, output), Error(AgentError)) {
  let attempts = turn.rejected + 1
  case turn.corrections {
    NoCorrections -> Ok(InvalidOutput(OutputInvalid(attempts), fault))
    AllowCorrections(remaining, feedback) -> {
      use hint <- try(feedback(fault))
      let next = create_successor(model, UserMessage([UserText(hint)]), [])
      Ok(
        NextTurn(CheckedTurn(
          state: next,
          corrections: remaining_policy(remaining, feedback),
          rejected: attempts,
        )),
      )
    }
  }
}

fn remaining_policy(
  remaining: Int,
  feedback: fn(SchemaFault) -> Result(String, Error(AgentError)),
) -> CorrectionPolicy {
  case remaining {
    1 -> NoCorrections
    _ -> AllowCorrections(remaining - 1, feedback)
  }
}

fn create_checked_cursor(
  agent: Agent(services, input, output),
  sequence: Sequence(output),
  transform: fn(output) -> mapped,
) -> Cursor(mapped) {
  // The cursor retains the parent's final output checks across child replies.
  create_cursor(sequence, transform, fn(body) { validate_final(agent, body) })
}

fn validate_final(
  agent: Agent(services, input, output),
  body: String,
) -> Result(Nil, Error(AgentError)) {
  validate_content(agent, OutputText(body))
}

fn build_state(
  agent: Agent(services, input, output),
  value: input,
  binding: Binding,
  transform: fn(output) -> mapped,
  parent: Option(LocalContract),
) -> State(services, mapped) {
  case get_path(agent) {
    Initial(pass, [_, ..] as channels) ->
      build_input_posts(
        agent,
        pass(value),
        channels,
        binding,
        transform,
        parent,
      )
    Linked(Direct(encode), sequence) ->
      build_direct_state(
        agent,
        binding,
        encode(value),
        create_checked_cursor(agent, sequence, transform),
        parent,
      )
    _ -> build_model_state(agent, value, binding, transform, parent)
  }
}

fn build_input_posts(
  agent: Agent(services, input, output),
  value: output,
  channels: List(Topic(output)),
  binding: Binding,
  transform: fn(output) -> mapped,
  parent: Option(LocalContract),
) -> State(services, mapped) {
  case build_deliveries(channels, value) {
    Error(reason) -> Unprepared(reason)
    Ok(deliveries) ->
      build_checked_posts(
        agent,
        binding,
        deliveries,
        Final(transform(value), parent),
      )
  }
}

fn build_checked_posts(
  agent: Agent(services, input, output),
  binding: Binding,
  deliveries: List(Prepared),
  next: Response(mapped),
) -> State(services, mapped) {
  case try_map(deliveries, validate_post(_, agent)) {
    Error(reason) -> Unprepared(reason)
    Ok(_) -> build_posts(binding, deliveries, next, 1)
  }
}

fn validate_post(
  delivery: Prepared,
  agent: Agent(services, input, output),
) -> Result(Nil, Error(AgentError)) {
  use Nil <- try(validate_content(agent, InputText(delivery.body)))
  validate_delivery(delivery, agent)
}

fn validate_delivery(
  delivery: Prepared,
  agent: Agent(services, input, output),
) -> Result(Nil, Error(AgentError)) {
  validate_final(agent, delivery.body)
}

fn build_direct_state(
  agent: Agent(services, input, output),
  binding: Binding,
  request: Result(Launch, Error(AgentError)),
  cursor: Cursor(mapped),
  parent: Option(LocalContract),
) -> State(services, mapped) {
  case request {
    Error(reason) -> Unprepared(reason)
    Ok(launch) -> build_direct_launch(agent, binding, launch, cursor, parent)
  }
}

fn build_direct_launch(
  agent: Agent(services, input, output),
  binding: Binding,
  launch: Launch,
  cursor: Cursor(mapped),
  parent: Option(LocalContract),
) -> State(services, mapped) {
  case
    validate_content(agent, InputText(to_string(input_to_json(launch.input))))
  {
    Error(reason) -> Unprepared(reason)
    Ok(Nil) -> {
      let next = Cursor(..cursor, position: 1 + length(launch.deliveries))
      build_checked_posts(
        agent,
        binding,
        launch.deliveries,
        Dispatch(next, launch.input, parent),
      )
    }
  }
}

fn build_model_state(
  agent: Agent(services, input, output),
  value: input,
  binding: Binding,
  transform: fn(output) -> mapped,
  parent: Option(LocalContract),
) -> State(services, mapped) {
  case create_initial_work(agent, value) {
    Error(reason) -> Unprepared(reason)
    Ok(work) -> {
      let agent = set_update_input(agent, value)
      let channels = get_model_topics(agent)
      // Only the local state stores the framework callback for typed output.
      Pending(
        Turn(binding, work, [], fn(raw) {
          apply_transform(raw, agent, transform, parent, channels)
        }),
      )
    }
  }
}

fn get_model_topics(
  agent: Agent(services, input, output),
) -> List(Topic(output)) {
  case get_path(agent) {
    ModelOnly(channels) -> channels
    _ -> []
  }
}

fn apply_transform(
  raw: String,
  agent: Agent(services, input, output),
  transform: fn(output) -> mapped,
  parent: Option(LocalContract),
  channels: List(Topic(output)),
) -> Result(Response(mapped), Error(AgentError)) {
  case get_path(agent) {
    Linked(FromModel(_, read), sequence) -> {
      use Nil <- try(validate_content(agent, OutputText(raw)))
      use launch <- try(read(raw))
      use _ <- try(try_map(launch.deliveries, validate_delivery(_, agent)))
      let cursor = create_checked_cursor(agent, sequence, transform)
      let next = Cursor(..cursor, position: 1 + length(launch.deliveries))
      Ok(Posts(launch.deliveries, Dispatch(next, launch.input, parent)))
    }
    _ -> {
      use value <- try(parse_output(agent, raw))
      use deliveries <- try(build_deliveries(channels, value))
      use _ <- try(try_map(deliveries, validate_delivery(_, agent)))
      Ok(Posts(deliveries, Final(transform(value), parent)))
    }
  }
}

fn create_stage(
  binding: Binding,
  cursor: Cursor(output),
  input: DispatchInput,
  parent: Option(LocalContract),
) -> State(services, output) {
  case input {
    Send(selected) -> create_child_stage(binding, cursor, selected, parent)
    Scatter(batch) -> {
      let work = ParallelWork(int_to_string(cursor.position), batch)
      Gathering(StepRequest(work, binding, BranchAnswers), cursor, parent)
    }
  }
}

fn create_child_stage(
  binding: Binding,
  cursor: Cursor(output),
  selected: Selected,
  parent: Option(LocalContract),
) -> State(services, output) {
  let Selected(target, input) = selected
  let work =
    StageWork(
      target.version,
      create_stage_key(cursor.position, target.routing),
      target.structure.name,
      input,
    )
  Stage(
    StepRequest(work, binding, StageAnswer),
    Composed(target, cursor, parent),
  )
}

fn create_stage_key(position: Int, routing: Routing) -> String {
  case routing {
    Classifier(..) -> int_to_string(position) <> "/choice"
    _ -> int_to_string(position)
  }
}

fn apply_cursor(
  request: StepRequest(StageWork, StageResult),
  target: Target,
  cursor: Cursor(output),
  body: String,
  parent: Option(LocalContract),
) -> Result(State(services, output), Error(AgentError)) {
  let binding = create_successor_binding(request.binding)
  case target.routing {
    Classifier(_, choose) -> {
      use selected <- try(choose(body, to_string(request.work.input)))
      let destination = create_destination(selected.target, target)
      Ok(create_child_stage(
        binding,
        cursor,
        Selected(destination, selected.input),
        parent,
      ))
    }
    _ ->
      apply_receipt(binding, cursor, Receipt(target.contract, body, []), parent)
  }
}

fn create_destination(target: Target, classifier: Target) -> Target {
  Target(..target, routing: Destination(classifier.agent, classifier.version))
}

fn apply_receipt(
  binding: Binding,
  cursor: Cursor(output),
  body: Receipt,
  parent: Option(LocalContract),
) -> Result(State(services, output), Error(AgentError)) {
  case cursor.remaining {
    [] -> map_result(cursor.read(body), Complete)
    [link, ..rest] -> {
      let next =
        Cursor(..cursor, remaining: rest, position: cursor.position + 1)
      apply_link(binding, next, body, parent, link)
    }
  }
}

fn apply_link(
  binding: Binding,
  next: Cursor(output),
  body: Receipt,
  parent: Option(LocalContract),
  link: Link,
) -> Result(State(services, output), Error(AgentError)) {
  case link {
    Publish(prepare) -> {
      use Nil <- try(next.check(body.body))
      use delivery <- try(prepare(body))
      use Nil <- try(next.check(delivery.body))
      let work = PublicationWork(int_to_string(next.position), delivery.build)
      Ok(Publishing(StepRequest(work, binding, Published), next, body, parent))
    }
    Link(_, convert) -> {
      use input <- try(convert(body))
      Ok(create_stage(binding, next, input, parent))
    }
  }
}

fn create_successor_binding(binding: Binding) -> Binding {
  Binding(
    binding.execution,
    binding.position + 1,
    new(),
    binding.completed_turns,
  )
}

fn create_request_binding(reference: String) -> Binding {
  Binding(reference, 0, new(), 0)
}

fn require_binding(
  state: State(services, output),
) -> Result(Binding, Error(AgentError)) {
  case state {
    Unprepared(reason) -> Error(reason)
    Complete(_) -> Error(create_mismatch(WrongStep))
    Pending(turn) -> Ok(turn.binding)
    Stage(request, _) -> Ok(request.binding)
    Gathering(request, ..) -> Ok(request.binding)
    Publishing(request, ..) | Posting(request, ..) -> Ok(request.binding)
    CollectInput(request, _) -> Ok(request.binding)
  }
}

fn get_pending_plan(turn: Turn(output)) -> Plan(output) {
  case turn.proposals {
    [] -> NeedModel(StepRequest(turn.work, turn.binding, ModelAnswer))
    proposals ->
      NeedTools(StepRequest(
        ToolBatch(proposals, turn.work.tools),
        turn.binding,
        ToolAnswers,
      ))
  }
}

// Check request identity before accepting a failure or interpreting a value.
fn route_reply(
  state: State(services, output),
  current: Bool,
  result: Result(Observation, Error(AgentError)),
) -> Result(State(services, output), Error(AgentError)) {
  case current, state, result {
    True, _, Error(reason) -> Error(reason)
    True, Pending(turn), Ok(ModelAnswer(answer)) ->
      apply_model_reply(turn, answer)
    True, Pending(turn), Ok(FallbackAnswer(work, answer)) ->
      apply_model_reply(Turn(..turn, work:), answer)
    True, Pending(turn), Ok(ToolAnswers(batch)) ->
      apply_tool_results(turn, batch.results)
    True, Posting(request, remaining, next, position), Ok(Published(_)) ->
      Ok(build_posts(
        create_successor_binding(request.binding),
        remaining,
        next,
        position + 1,
      ))
    True, Publishing(request, cursor, body, parent), Ok(Published(_)) ->
      apply_receipt(
        create_successor_binding(request.binding),
        cursor,
        body,
        parent,
      )
    True, Gathering(request, cursor, parent), Ok(BranchAnswers(answers)) ->
      apply_answers(request, cursor, parent, answers)
    True, Stage(request, schema), Ok(StageAnswer(answer)) ->
      apply_stage_result(request, schema, answer)
    True, CollectInput(_, schema), Ok(SubmittedData(answer)) ->
      apply_data(answer.value, schema)
    _, _, _ -> Error(create_mismatch(WrongBranch))
  }
}

fn apply_answers(
  request: StepRequest(ParallelWork, List(BranchAnswer)),
  cursor: Cursor(output),
  parent: Option(LocalContract),
  answers: List(BranchAnswer),
) -> Result(State(services, output), Error(AgentError)) {
  use parts <- try(join_answers(request.work.batch, answers))
  apply_join(request, cursor, parent, parts)
}

fn apply_join(
  request: StepRequest(ParallelWork, List(BranchAnswer)),
  cursor: Cursor(output),
  parent: Option(LocalContract),
  parts: List(#(Int, String)),
) -> Result(State(services, output), Error(AgentError)) {
  let body = "[" <> join(map(parts, get_body), ",") <> "]"
  let receipt = Receipt(create_contract(request.work.batch, Nil), body, parts)
  apply_receipt(
    create_successor_binding(request.binding),
    cursor,
    receipt,
    parent,
  )
}

fn get_body(part: #(Int, String)) -> String {
  part.1
}

fn join_answers(
  batch: Batch,
  answers: List(BranchAnswer),
) -> Result(List(#(Int, String)), Error(AgentError)) {
  let expected = index_map(batch.branches, create_expected)
  use pairs <- try(build_answer_pairs(batch.order, expected, answers))
  use joined <- try(try_fold(pairs, Join([], []), add_answer))
  join_parts(batch.rule, joined, reverse(joined.failures), length(joined.parts))
}

fn build_answer_pairs(
  order: JoinOrder,
  expected: List(#(Int, Branch)),
  answers: List(BranchAnswer),
) -> Result(List(#(#(Int, Branch), BranchAnswer)), Error(AgentError)) {
  case order {
    ByPosition -> strict_zip(expected, answers) |> map_error(invalid_batch)
    ByCommit(_) -> {
      use #(_, pairs) <- try(try_fold(
        answers,
        #(from_list(expected), []),
        add_ballot_pair,
      ))
      Ok(reverse(pairs))
    }
  }
}

fn add_ballot_pair(
  pending: #(Dict(Int, Branch), List(#(#(Int, Branch), BranchAnswer))),
  answer: BranchAnswer,
) -> Result(
  #(Dict(Int, Branch), List(#(#(Int, Branch), BranchAnswer))),
  Error(AgentError),
) {
  use branch <- try(get(pending.0, answer.index) |> map_error(invalid_batch))
  let pair = #(#(answer.index, branch), answer)
  Ok(#(delete(pending.0, answer.index), [pair, ..pending.1]))
}

fn create_expected(branch: Branch, index: Int) -> #(Int, Branch) {
  #(index, branch)
}

fn join_parts(
  rule: Requirement,
  joined: Join,
  failures: List(Error(AgentError)),
  count: Int,
) -> Result(List(#(Int, String)), Error(AgentError)) {
  case rule, failures, count {
    Every, [failure, ..], _ -> Error(failure)
    Minimum(needed), [failure, ..], successes if successes < needed ->
      Error(failure)
    _, _, _ -> Ok(reverse(joined.parts))
  }
}

fn invalid_batch(_reason: Nil) -> Error(AgentError) {
  create_mismatch(IncompatibleAnswer)
}

fn add_answer(
  joined: Join,
  pair: #(#(Int, Branch), BranchAnswer),
) -> Result(Join, Error(AgentError)) {
  let #(#(index, branch), answer) = pair
  let target = branch.selected.target
  case
    #(index, target.agent, target.version)
    == #(answer.index, answer.agent, answer.version)
  {
    False -> Error(create_mismatch(IncompatibleAnswer))
    True -> add_branch_result(joined, branch, answer)
  }
}

fn add_branch_result(
  joined: Join,
  branch: Branch,
  answer: BranchAnswer,
) -> Result(Join, Error(AgentError)) {
  case answer.result {
    Error(reason) -> Ok(Join(..joined, failures: [reason, ..joined.failures]))
    Ok(value) -> {
      let body = to_string(value)
      use Nil <- try(branch.validate(body))
      Ok(Join(..joined, parts: [#(answer.index, body), ..joined.parts]))
    }
  }
}

fn apply_stage_result(
  request: StepRequest(StageWork, StageResult),
  reader: Reader(output),
  answer: StageResult,
) -> Result(State(services, output), Error(AgentError)) {
  case
    #(request.work.definition, request.work.key)
    == #(answer.definition, answer.key),
    reader
  {
    True, Standalone(schema) -> apply_data(answer.value, schema)
    True, Composed(target, cursor, parent) ->
      apply_cursor(request, target, cursor, to_string(answer.value), parent)
    False, _ -> Error(create_mismatch(IncompatibleAnswer))
  }
}

fn apply_data(
  value: Json,
  schema: Schema(output),
) -> Result(State(services, output), Error(AgentError)) {
  map_result(parse_input(to_string(value), using: schema), Complete)
}

fn apply_model_reply(
  turn: Turn(output),
  answer: ModelResponse,
) -> Result(State(services, output), Error(AgentError)) {
  case answer.stop, filter_map(answer.parts, find_proposal) {
    EndOfTurn, [] -> apply_final_text(turn, answer.parts)
    ToolUseRequested, [_, ..] as proposals ->
      create_tool_turn(turn, answer.parts, proposals)
    _, _ -> Error(create_mismatch(IncompatibleAnswer))
  }
}

fn find_proposal(part: AssistantPart) -> Result(ToolProposal, Nil) {
  case part {
    ToolUse(call_id, name, arguments) ->
      Ok(ToolProposal(call_id, name, arguments))
    _ -> Error(Nil)
  }
}

fn apply_final_text(
  turn: Turn(output),
  parts: List(AssistantPart),
) -> Result(State(services, output), Error(AgentError)) {
  case filter_map(parts, find_text) {
    [] -> Error(create_mismatch(IncompatibleAnswer))
    texts -> {
      use response <- try(turn.read(concat(texts)))
      Ok(build_response(response, create_successor_binding(turn.binding)))
    }
  }
}

fn build_response(
  response: Response(output),
  binding: Binding,
) -> State(services, output) {
  case response {
    Posts(deliveries, next) -> build_posts(binding, deliveries, next, 1)
    Final(value, _) -> Complete(value)
    Dispatch(cursor, input, parent) ->
      create_stage(binding, cursor, input, parent)
  }
}

fn build_posts(
  binding: Binding,
  deliveries: List(Prepared),
  next: Response(output),
  position: Int,
) -> State(services, output) {
  case deliveries {
    [] -> build_response(next, binding)
    [first, ..remaining] -> {
      let work = PublicationWork(int_to_string(position), first.build)
      Posting(StepRequest(work, binding, Published), remaining, next, position)
    }
  }
}

fn find_text(part: AssistantPart) -> Result(String, Nil) {
  case part {
    AssistantText(text) -> Ok(text)
    _ -> Error(Nil)
  }
}

fn create_tool_turn(
  turn: Turn(output),
  parts: List(AssistantPart),
  proposals: List(ToolProposal),
) -> Result(State(services, output), Error(AgentError)) {
  let calls = map(proposals, get_call_id)
  case unique(calls) == calls {
    False -> Error(create_mismatch(IncompatibleAnswer))
    True -> Ok(create_successor(turn, AssistantMessage(parts), proposals))
  }
}

fn get_call_id(proposal: ToolProposal) -> String {
  proposal.call_id
}

// Proposals have distinct call IDs. Equal lengths plus a successful lookup
// for every (ID, name) pair exclude missing, duplicate and foreign entries.
fn apply_tool_results(
  turn: Turn(output),
  results: List(ToolResult),
) -> Result(State(services, output), Error(AgentError)) {
  use ordered <- try(validate_results(turn.proposals, results))
  let binding = turn.binding
  let advanced =
    Binding(..binding, completed_turns: binding.completed_turns + 1)
  Ok(
    create_successor(
      Turn(..turn, binding: advanced),
      ToolResultMessage(ordered),
      [],
    ),
  )
}

fn validate_results(
  proposals: List(ToolProposal),
  results: List(ToolResult),
) -> Result(List(ToolResult), Error(AgentError)) {
  case length(proposals) == length(results) {
    False -> Error(create_mismatch(InvalidToolResults))
    True -> sort_results(proposals, from_list(map(results, result_to_pair)))
  }
}

fn result_to_pair(result: ToolResult) -> #(#(String, String), ToolResult) {
  #(#(result.call_id, result.name), result)
}

fn sort_results(
  proposals: List(ToolProposal),
  indexed: Dict(#(String, String), ToolResult),
) -> Result(List(ToolResult), Error(AgentError)) {
  try_map(proposals, find_result(_, indexed))
}

fn find_result(
  proposal: ToolProposal,
  indexed: Dict(#(String, String), ToolResult),
) -> Result(ToolResult, Error(AgentError)) {
  case get(indexed, #(proposal.call_id, proposal.name)) {
    Ok(result) -> Ok(result)
    Error(Nil) -> Error(create_mismatch(InvalidToolResults))
  }
}

fn create_successor(
  turn: Turn(output),
  message: Message,
  proposals: List(ToolProposal),
) -> State(services, output) {
  let binding = create_successor_binding(turn.binding)
  let work =
    ModelWork(..turn.work, messages: append(turn.work.messages, [message]))
  Pending(Turn(binding, work, proposals, turn.read))
}

fn validate_position(
  expected: Binding,
  actual: Binding,
) -> Result(Nil, Error(AgentError)) {
  case
    expected.execution == actual.execution,
    expected.position == actual.position
  {
    False, _ -> Error(create_mismatch(WrongExecution))
    True, False -> Error(create_mismatch(WrongStep))
    True, True -> Ok(Nil)
  }
}

fn create_mismatch(cause: ReplyMismatch) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, InvalidStepReply(cause)))
}

fn create_initial_work(
  agent: Agent(services, input, output),
  value: input,
) -> Result(ModelWork, Error(AgentError)) {
  use definition <- try(validate_agent(agent))
  use text <- try(format_input(agent, value))
  Ok(create_model_work(definition, [UserMessage([UserText(text)])]))
}

fn create_model_work(
  definition: ModelDefinition,
  messages: List(Message),
) -> ModelWork {
  ModelWork(
    definition.model,
    map(definition.instructions, StableInstructions),
    definition.tools,
    messages,
    definition.output,
  )
}

fn interruption_to_result(observation: Interruption) -> ToolResult {
  case observation {
    RecordedResult(result) -> result
    NotDispatched(id, name, by, reason) ->
      ToolResult(id, name, [], Cancelled(by, reason))
    UnconfirmedEffect(id, name) -> ToolResult(id, name, [], OutcomeUnknown)
  }
}

fn prepare_memory(
  selection: Recall(services, input, output, item),
  row: Sourced(item),
) {
  let text = item_to_text(selection.memory, row.value)
  use Nil <- try(validate_content(selection.agent, InputText(text)))
  Ok(UserMessage([UserText(text)]))
}
