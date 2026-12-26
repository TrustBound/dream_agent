//// Define tools independently of a runtime. The harness selects and
//// authorizes each invocation and supplies its services at the call site.

import dream_access.{type Actor, type Approval}
import dream_agent/action.{
  type ActionRef, type ActionRevision, type AttemptId, type BusinessPrecondition,
  type DestinationCapabilities, type Lookup, type LookupContext, Unsupported,
}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RemoteTaskId, type RunId}
import dream_agent/message.{type ResultPart, ResultText}
import dream_agent/provider.{
  type ToolDefinition, MemoryToolDefinition, StrictToolDefinition,
  ToolDefinition,
}
import dream_agent/question.{
  type Question, type QuestionPolicy, type QuestionRequest,
  build_question_request, choice_schema,
}
import dream_agent/schema.{
  type Schema, parse_input, schema_to_json, string_schema,
}
import dream_agent/worker.{type MemoryBudget}
import dream_errors.{type Error}
import gleam/json.{type Json, to_string}
import gleam/option.{type Option, None, Some, is_some}
import gleam/result.{map, try}

/// The invocation facts that belong to one attempt. The actor carries
/// opaque agent references. The path and provider call ID are labels only.
pub type ToolCall {
  /// Bind the intended action before dispatch and keep services separate.
  ToolCall(
    run_id: RunId,
    call_id: String,
    action_ref: ActionRef,
    revision: ActionRevision,
    attempt: AttemptId,
    actor: Actor,
    precondition: Option(BusinessPrecondition),
    agent_path: String,
  )
}

/// How the handler applies an action. This never schedules another attempt.
pub type Idempotency {
  /// Reconcile a possible effect before considering another invocation.
  NotIdempotent
  /// Applying the same operation again has the same effect.
  Idempotent
  /// The handler supplies a stable key. Verify destination support separately.
  IdempotentByKey
}

/// The bound operation determines what planning can do. A tool name is
/// never evidence of its purpose.
pub type ToolPurpose {
  /// An ordinary handler can change the outside world.
  Effectful
  /// The author declares that the handler performs only reads.
  ReadOnly
  /// The built-in tool returns a proposal for review without an external call.
  PlanPresentation
}

/// What an author declares about execution, visible before dispatch.
pub type ToolContract {
  /// An absent destination declaration makes no promise about its behavior.
  ToolContract(
    read_only: Bool,
    idempotency: Idempotency,
    destination: Option(DestinationCapabilities),
    supports_lookup: Bool,
  )
}

/// Distinguish model-ready content from a pending request for data.
pub type ToolOutput {
  /// The integration supplies permitted result content.
  ToolOutput(parts: List(ResultPart))
  /// Pause here. Do not send the proposal to the model as a result.
  AwaitingAnswer(request: QuestionRequest)
  /// A remote tool yielded. Recover its journaled task before polling.
  AwaitingRemoteTask(server: String, id: RemoteTaskId)
  /// Open a plan decision for the trusted reviewer. Keep the text private.
  AwaitingPlanApproval(plan: String, approval: Approval)
}

/// Model-facing failures remain distinct from invalid input and configuration.
pub type ToolFailure {
  /// Report an unsuccessful operation to the caller.
  ToolFailure(message: String)
  /// Suggest correcting the arguments. The caller decides what happens next.
  RetryWith(message: String)
}

/// A domain response from the selected handler.
pub type ToolReply(value) {
  /// The integration returned a value.
  Returned(value)
  /// The integration reported a typed failure. This does not prove no effect.
  Rejected(reason: ToolFailure)
}

/// A validated input bound to its original handler. Keep it local, alongside
/// the actual proposal and current authority for this invocation.
pub opaque type Prepared(services) {
  /// The typed value and its matching handler travel together.
  Ready(invoke: fn(ToolCall, services) -> ToolReply(ToolOutput))
  /// A validated question can be suspended without calling a service.
  QuestionReady(request: QuestionRequest)
  /// Only the bound plan tool can construct a prepared plan.
  PlanReady(plan: String, approval: Approval)
}

/// A reusable tool with a typed reader paired with its handler.
/// A tool never needs to hold a service instance or an actor.
pub opaque type Tool(services) {
  /// Only the provider definition is advertised to a model.
  Tool(
    definition: Result(ToolDefinition, Error(AgentError)),
    prepare: fn(String) -> Result(Prepared(services), Error(AgentError)),
    purpose: ToolPurpose,
    idempotency: Idempotency,
    destination: Option(DestinationCapabilities),
    memory: Option(MemoryBudget),
    status: Option(
      fn(ActionRef, LookupContext, services) -> Result(Lookup, ToolFailure),
    ),
  )
}

/// Override the inherited budget when this tool is admitted by the managed batch runner. Standalone handlers remain harness-owned.
///
/// ### Budget a managed worker <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/worker_memory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/tool.{type Tool, set_memory}
/// import dream_agent/worker.{
///   type MemoryBudget, type WorkerPolicy, type WorkerStop, Bytes,
///   create_memory_budget, run_application,
/// }
/// import gleam/option.{type Option, None}
///
/// pub fn budget(bytes: Int) -> Option(MemoryBudget) {
///   create_memory_budget(Bytes(bytes))
/// }
///
/// pub fn read_report(
///   report: Tool(services),
///   allowance: MemoryBudget,
/// ) -> Tool(services) {
///   set_memory(report, allowance)
/// }
///
/// pub fn apply_total(
///   value: Int,
///   policy: WorkerPolicy,
/// ) -> Result(Int, WorkerStop) {
///   run_application(value, operation: double, policy:, override: None)
/// }
///
/// fn double(value: Int) -> Int {
///   value * 2
/// }
/// ```
pub fn set_memory(
  tool: Tool(services),
  budget: MemoryBudget,
) -> Tool(services) {
  Tool(..tool, memory: Some(budget))
}

@internal
pub fn get_memory(tool: Tool(services)) -> Option(MemoryBudget) {
  tool.memory
}

/// Pair a schema and a handler at compile time. Pass a named function
/// and supply current services later. The initial contract is NotIdempotent.
///
/// ### Inject a greeting per call <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/echo_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/schema.{string_schema}
/// import dream_agent/tool.{
///   type Tool, type ToolCall, type ToolFailure, type ToolOutput, set_read_only,
///   text_output, tool,
/// }
///
/// pub fn echo_tool() -> Tool(String) {
///   tool(
///     name: "greet",
///     description: "Greet a person",
///     input: string_schema(),
///     run: greet,
///   )
///   |> set_read_only
/// }
///
/// fn greet(
///   name: String,
///   _call: ToolCall,
///   greeting: String,
/// ) -> Result(ToolOutput, ToolFailure) {
///   Ok(text_output(greeting <> " " <> name))
/// }
/// ```
pub fn tool(
  name name: String,
  description description: String,
  input input: Schema(input),
  run handler: fn(input, ToolCall, services) -> Result(ToolOutput, ToolFailure),
) -> Tool(services) {
  // The stored callback keeps the matching schema and handler together.
  create_operation(name, description, input, fn(raw) {
    build_invocation(raw, input, handler)
  })
}

@internal
pub fn create_memory_tool(
  input: Schema(input),
  handler: fn(input, ToolCall, services) -> Result(ToolOutput, ToolFailure),
) -> Tool(services) {
  let operation =
    tool(
      "memory",
      "View, create, str_replace, insert, delete or rename files under /memories",
      input,
      handler,
    )
  Tool(
    ..operation,
    definition: map(operation.definition, create_memory_definition),
  )
}

/// Let the model submit plan text for a decision. The harness chooses
/// the reviewer. No supplied name or handler can receive this capability.
///
/// ### Register a plan reviewer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/plan_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Approval}
/// import dream_agent/tool.{
///   type Tool, type ToolPurpose, create_plan_tool, get_purpose,
/// }
///
/// pub fn plan_tool(reviewer: Approval) -> Tool(services) {
///   create_plan_tool(reviewer)
/// }
///
/// pub fn inspect_tool(operation: Tool(services)) -> ToolPurpose {
///   get_purpose(operation)
/// }
/// ```
pub fn create_plan_tool(approval: Approval) -> Tool(services) {
  let input = string_schema()
  // This stored callback keeps the trusted reviewer out of the model input.
  let operation =
    create_operation(
      "present_plan",
      "Present a plan for approval",
      input,
      fn(raw) { build_plan(raw, input, approval) },
    )
  Tool(..operation, purpose: PlanPresentation)
}

/// Register the choice question capability. The model proposes the
/// question. Only the harness can supply the respondent policy.
///
/// ### Register a question tool with an explicit fallback <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/survey.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Matcher}
/// import dream_agent/question.{Declined, create_question_policy, set_answer_after}
/// import dream_agent/tool.{type Tool, create_question_tool}
/// import gleam/time/duration.{type Duration}
///
/// pub fn survey(respondent: Matcher, delay: Duration) -> Tool(services) {
///   create_question_policy(answered_by: respondent)
///   |> set_answer_after(after: delay, with: Declined)
///   |> create_question_tool
/// }
/// ```
pub fn create_question_tool(policy: QuestionPolicy) -> Tool(services) {
  let input = choice_schema()
  // The stored callback binds the model input to the trusted policy.
  create_operation(
    "ask_question",
    "Ask a person to choose among the supplied options",
    input,
    fn(raw) { build_question_reply(raw, input, policy) },
  )
}

/// Ask a compatible provider to enforce this tool's input schema. The local
/// reader still checks the submitted arguments before calling the handler.
///
/// ### Require a schema for one tool <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/strict_lookup.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/schema.{build_schema, field, integer_schema}
/// import dream_agent/tool.{
///   type Tool, type ToolCall, type ToolFailure, type ToolOutput, set_read_only,
///   set_strict_input, tool,
/// }
///
/// pub fn strict_lookup(
///   read: fn(Int, ToolCall, services) -> Result(ToolOutput, ToolFailure),
/// ) -> Tool(services) {
///   let input = {
///     use number <- field("number", integer_schema(), "Order number")
///     build_schema(number)
///   }
///   tool(name: "lookup", description: "Look up an order", input:, run: read)
///   |> set_read_only
///   |> set_strict_input
/// }
/// ```
pub fn set_strict_input(tool: Tool(services)) -> Tool(services) {
  Tool(..tool, definition: map(tool.definition, create_strict_definition))
}

/// Declare that this integration only reads. The declaration grants no access.
///
/// ### Inject a greeting per call <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/echo_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/schema.{string_schema}
/// import dream_agent/tool.{
///   type Tool, type ToolCall, type ToolFailure, type ToolOutput, set_read_only,
///   text_output, tool,
/// }
///
/// pub fn echo_tool() -> Tool(String) {
///   tool(
///     name: "greet",
///     description: "Greet a person",
///     input: string_schema(),
///     run: greet,
///   )
///   |> set_read_only
/// }
///
/// fn greet(
///   name: String,
///   _call: ToolCall,
///   greeting: String,
/// ) -> Result(ToolOutput, ToolFailure) {
///   Ok(text_output(greeting <> " " <> name))
/// }
/// ```
pub fn set_read_only(tool: Tool(services)) -> Tool(services) {
  case tool.purpose {
    PlanPresentation -> tool
    Effectful | ReadOnly -> Tool(..tool, purpose: ReadOnly)
  }
}

/// State how the handler implements repetition independently of the destination.
///
/// ### Inspect independent destination guarantees <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/guarantees.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/action.{type DestinationCapabilities}
/// import dream_agent/tool.{
///   type Tool, type ToolContract, IdempotentByKey, get_contract,
///   set_destination_capabilities, set_idempotency,
/// }
///
/// pub fn guarantees(
///   operation: Tool(services),
///   destination: DestinationCapabilities,
/// ) -> ToolContract {
///   operation
///   |> set_idempotency(IdempotentByKey)
///   |> set_destination_capabilities(destination)
///   |> get_contract
/// }
/// ```
pub fn set_idempotency(
  tool: Tool(services),
  mode: Idempotency,
) -> Tool(services) {
  Tool(..tool, idempotency: mode)
}

/// Report destination enforcement separately from the handler's use of a key.
///
/// ### Inspect independent destination guarantees <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/guarantees.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/action.{type DestinationCapabilities}
/// import dream_agent/tool.{
///   type Tool, type ToolContract, IdempotentByKey, get_contract,
///   set_destination_capabilities, set_idempotency,
/// }
///
/// pub fn guarantees(
///   operation: Tool(services),
///   destination: DestinationCapabilities,
/// ) -> ToolContract {
///   operation
///   |> set_idempotency(IdempotentByKey)
///   |> set_destination_capabilities(destination)
///   |> get_contract
/// }
/// ```
pub fn set_destination_capabilities(
  tool: Tool(services),
  capabilities: DestinationCapabilities,
) -> Tool(services) {
  Tool(..tool, destination: Some(capabilities))
}

/// Register a read-only status callback. It must never repeat the action.
///
/// ### Register a separate status reader <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/status_reader.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/action.{
///   type ActionRef, type Lookup, type LookupContext, Inconclusive, Observed,
/// }
/// import dream_agent/goal.{type EvidenceRef}
/// import dream_agent/tool.{type Tool, type ToolFailure, set_action_status}
/// import gleam/dict.{type Dict, get}
///
/// pub type Receipts =
///   Dict(ActionRef, EvidenceRef)
///
/// pub fn status_reader(operation: Tool(Receipts)) -> Tool(Receipts) {
///   set_action_status(operation, read: read_receipt)
/// }
///
/// fn read_receipt(
///   action: ActionRef,
///   _context: LookupContext,
///   receipts: Receipts,
/// ) -> Result(Lookup, ToolFailure) {
///   case get(receipts, action) {
///     Ok(receipt) -> Ok(Observed([receipt]))
///     Error(Nil) -> Ok(Inconclusive([]))
///   }
/// }
/// ```
pub fn set_action_status(
  tool: Tool(services),
  read read: fn(ActionRef, LookupContext, services) ->
    Result(Lookup, ToolFailure),
) -> Tool(services) {
  Tool(..tool, status: Some(read))
}

/// Inspect the capability of the registered tool before selecting a mode.
///
/// ### Register a plan reviewer <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/plan_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type Approval}
/// import dream_agent/tool.{
///   type Tool, type ToolPurpose, create_plan_tool, get_purpose,
/// }
///
/// pub fn plan_tool(reviewer: Approval) -> Tool(services) {
///   create_plan_tool(reviewer)
/// }
///
/// pub fn inspect_tool(operation: Tool(services)) -> ToolPurpose {
///   get_purpose(operation)
/// }
/// ```
pub fn get_purpose(tool: Tool(services)) -> ToolPurpose {
  tool.purpose
}

/// Inspect execution properties. Only a registered reader implies lookup support.
///
/// ### Inspect independent destination guarantees <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/guarantees.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/action.{type DestinationCapabilities}
/// import dream_agent/tool.{
///   type Tool, type ToolContract, IdempotentByKey, get_contract,
///   set_destination_capabilities, set_idempotency,
/// }
///
/// pub fn guarantees(
///   operation: Tool(services),
///   destination: DestinationCapabilities,
/// ) -> ToolContract {
///   operation
///   |> set_idempotency(IdempotentByKey)
///   |> set_destination_capabilities(destination)
///   |> get_contract
/// }
/// ```
pub fn get_contract(tool: Tool(services)) -> ToolContract {
  ToolContract(
    tool.purpose == ReadOnly,
    tool.idempotency,
    tool.destination,
    is_some(tool.status),
  )
}

/// Get the provider-facing name, description and schema before dispatch.
///
/// ### Inspect the provider definition <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/advertisement.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/provider.{type ToolDefinition}
/// import dream_agent/tool.{type Tool, get_definition}
/// import dream_errors.{type Error}
///
/// pub fn advertisement(
///   operation: Tool(services),
/// ) -> Result(ToolDefinition, Error(AgentError)) {
///   get_definition(operation)
/// }
/// ```
pub fn get_definition(
  tool: Tool(services),
) -> Result(ToolDefinition, Error(AgentError)) {
  tool.definition
}

/// Parse the provider arguments and invoke the handler with the supplied services.
/// This executes application code. The caller must check current permission,
/// the approved action and its revision before calling this function.
///
/// ### Run an authorized tool call <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/invocation.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/tool.{
///   type Tool, type ToolCall, type ToolOutput, type ToolReply, run_tool,
/// }
/// import dream_errors.{type Error}
///
/// pub fn invocation(
///   operation: Tool(services),
///   call: ToolCall,
///   services: services,
///   input: String,
/// ) -> Result(ToolReply(ToolOutput), Error(AgentError)) {
///   run_tool(operation, call, services, arguments: input)
/// }
/// ```
pub fn run_tool(
  tool: Tool(services),
  call: ToolCall,
  services: services,
  arguments arguments: String,
) -> Result(ToolReply(ToolOutput), Error(AgentError)) {
  use prepared <- try(build_call(tool, arguments:))
  Ok(run_prepared(prepared, call, services))
}

/// Validate arguments once and bind the decoded value to its handler.
/// This runs no tool. The caller must still authorize the effective action.
///
/// ### Validate before admitting a tool <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/prepared_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/tool.{
///   type Tool, type ToolCall, type ToolOutput, type ToolReply, build_call,
///   run_prepared,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn prepared_tool(
///   operation: Tool(services),
///   admit: fn() -> Result(ToolCall, Error(AgentError)),
///   services: services,
///   arguments raw: String,
/// ) -> Result(ToolReply(ToolOutput), Error(AgentError)) {
///   use input <- try(build_call(operation, arguments: raw))
///   use call <- try(admit())
///   Ok(run_prepared(input, call, services))
/// }
/// ```
pub fn build_call(
  tool: Tool(services),
  arguments raw: String,
) -> Result(Prepared(services), Error(AgentError)) {
  tool.prepare(raw)
}

/// Invoke the original handler after the harness admits this exact action.
/// Keep the prepared input local to this admission.
///
/// ### Validate before admitting a tool <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/prepared_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/tool.{
///   type Tool, type ToolCall, type ToolOutput, type ToolReply, build_call,
///   run_prepared,
/// }
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn prepared_tool(
///   operation: Tool(services),
///   admit: fn() -> Result(ToolCall, Error(AgentError)),
///   services: services,
///   arguments raw: String,
/// ) -> Result(ToolReply(ToolOutput), Error(AgentError)) {
///   use input <- try(build_call(operation, arguments: raw))
///   use call <- try(admit())
///   Ok(run_prepared(input, call, services))
/// }
/// ```
pub fn run_prepared(
  prepared: Prepared(services),
  call: ToolCall,
  services: services,
) -> ToolReply(ToolOutput) {
  case prepared {
    Ready(invoke) -> invoke(call, services)
    QuestionReady(request) -> Returned(AwaitingAnswer(request))
    PlanReady(plan, approval) -> Returned(AwaitingPlanApproval(plan, approval))
  }
}

/// Call only the status reader, after the harness authorizes the read.
/// A failure or inconclusive read makes no claim about the original write.
///
/// ### Read the status of an authorized action <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/observation.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/action.{type ActionRef, type Lookup, type LookupContext}
/// import dream_agent/tool.{type Tool, type ToolReply, run_lookup}
///
/// pub fn observation(
///   operation: Tool(services),
///   action: ActionRef,
///   context: LookupContext,
///   services: services,
/// ) -> ToolReply(Lookup) {
///   run_lookup(operation, action, context, services)
/// }
/// ```
pub fn run_lookup(
  tool: Tool(services),
  action: ActionRef,
  context: LookupContext,
  services: services,
) -> ToolReply(Lookup) {
  case tool.status {
    None -> Returned(Unsupported)
    Some(read) -> result_to_reply(read(action, context, services))
  }
}

/// Return plain text as a tool result.
///
/// ### Inject a greeting per call <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/echo_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/schema.{string_schema}
/// import dream_agent/tool.{
///   type Tool, type ToolCall, type ToolFailure, type ToolOutput, set_read_only,
///   text_output, tool,
/// }
///
/// pub fn echo_tool() -> Tool(String) {
///   tool(
///     name: "greet",
///     description: "Greet a person",
///     input: string_schema(),
///     run: greet,
///   )
///   |> set_read_only
/// }
///
/// fn greet(
///   name: String,
///   _call: ToolCall,
///   greeting: String,
/// ) -> Result(ToolOutput, ToolFailure) {
///   Ok(text_output(greeting <> " " <> name))
/// }
/// ```
pub fn text_output(text: String) -> ToolOutput {
  ToolOutput([ResultText(text)])
}

/// Encode a JSON value as one text result without another layer of quoting.
///
/// ### Encode a JSON result <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/structured_output.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/tool.{type ToolOutput, json_output}
/// import gleam/json.{int, object}
///
/// pub fn structured_output(amount: Int) -> ToolOutput {
///   json_output(object([#("amount", int(amount))]))
/// }
/// ```
pub fn json_output(value: Json) -> ToolOutput {
  text_output(to_string(value))
}

fn create_operation(
  name: String,
  description: String,
  input: Schema(input),
  prepare: fn(String) -> Result(Prepared(services), Error(AgentError)),
) -> Tool(services) {
  Tool(
    definition: map(schema_to_json(input), ToolDefinition(name, description, _)),
    prepare: prepare,
    purpose: Effectful,
    idempotency: NotIdempotent,
    destination: None,
    memory: None,
    status: None,
  )
}

fn build_plan(
  raw: String,
  input: Schema(String),
  approval: Approval,
) -> Result(Prepared(services), Error(AgentError)) {
  use plan <- try(parse_input(raw, using: input))
  Ok(PlanReady(plan, approval))
}

fn build_question_reply(
  raw: String,
  input: Schema(Question),
  policy: QuestionPolicy,
) -> Result(Prepared(services), Error(AgentError)) {
  use proposal <- try(parse_input(raw, using: input))
  use request <- try(build_question_request(proposal, policy))
  Ok(QuestionReady(request))
}

fn create_memory_definition(definition: ToolDefinition) -> ToolDefinition {
  MemoryToolDefinition(
    definition.name,
    definition.description,
    definition.input,
  )
}

fn create_strict_definition(definition: ToolDefinition) -> ToolDefinition {
  StrictToolDefinition(
    definition.name,
    definition.description,
    definition.input,
  )
}

fn build_invocation(
  raw: String,
  input: Schema(input),
  handler: fn(input, ToolCall, services) -> Result(ToolOutput, ToolFailure),
) -> Result(Prepared(services), Error(AgentError)) {
  use value <- try(parse_input(raw, using: input))
  // The stored callback pairs the decoded value with its original handler.
  Ok(
    Ready(fn(call, services) { apply_handler(handler, value, call, services) }),
  )
}

fn apply_handler(
  handler: fn(input, ToolCall, services) -> Result(ToolOutput, ToolFailure),
  value: input,
  call: ToolCall,
  services: services,
) -> ToolReply(ToolOutput) {
  result_to_reply(handler(value, call, services))
}

fn result_to_reply(result: Result(value, ToolFailure)) -> ToolReply(value) {
  case result {
    Ok(value) -> Returned(value)
    Error(reason) -> Rejected(reason)
  }
}
