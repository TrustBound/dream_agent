//// Pure planning for a caller-driven harness. Pending work and model
//// responses are private. None of these values represents permission.

import dream_agent/agent.{
  type Agent, type ModelDefinition, format_input, validate_agent,
}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type DefinitionVersion}
import dream_agent/message.{type Message, type ToolResult, UserMessage, UserText}
import dream_agent/provider.{
  type InstructionBlock, type Model, type ModelResponse, type ToolDefinition,
  StableInstructions,
}
import dream_errors.{type Error}
import gleam/json.{type Json}
import gleam/list.{map}
import gleam/option.{type Option}
import gleam/result.{map as map_result, try}

/// An immutable local snapshot. The caller owns execution and persistence.
pub opaque type State(services, output) {
  /// Planning reads an already prepared value and performs no effects.
  State(pending: Result(Plan(output), Error(AgentError)))
}

/// A request couples its work with the only type of answer it accepts.
pub opaque type StepRequest(work, answer) {
  /// Keep the answer encoder in memory, outside the portable reply.
  StepRequest(work: work, reference: String, encode: fn(answer) -> Observation)
}

/// The next unit of work, or the typed final value.
pub type Plan(output) {
  /// Request a model response. The harness selects the provider settings.
  NeedModel(StepRequest(ModelWork, ModelResponse))
  /// Resolve each proposal to an authorized action or supply a refusal.
  NeedTools(StepRequest(ToolBatch, ToolBatchResult))
  /// Apply a named operation under a versioned codec.
  NeedStage(StepRequest(StageWork, StageResult))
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
  Reply(reference: String, result: Result(Observation, Error(AgentError)))
}

type Observation {
  ModelAnswer(ModelResponse)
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
  State(create_initial_plan(agent, value, reference))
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
  state.pending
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
  Reply(request.reference, map_result(result, request.encode))
}

fn create_initial_plan(
  agent: Agent(services, input, output),
  value: input,
  reference: String,
) -> Result(Plan(output), Error(AgentError)) {
  use definition <- try(validate_agent(agent))
  use text <- try(format_input(agent, value))
  let work = create_model_work(definition, [UserMessage([UserText(text)])])
  Ok(NeedModel(StepRequest(work, reference, ModelAnswer)))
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
