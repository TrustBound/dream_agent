//// Proposals for trusted application checks. Only the harness supplies hooks.
//// Keep arguments private and resolve the tool from its managed registration.

import dream_access.{type Approval}
import dream_agent/access.{type ToolRef}
import dream_agent/message.{
  type Message, type ResultPart, type ToolResult, ToolResult,
}
import dream_agent/provider.{type ModelRequest, type ModelResponse, ModelRequest}
import dream_agent/tool.{type ToolCall}
import gleam/dynamic.{type Dynamic}
import gleam/erlang/process.{type Pid}
import gleam/erlang/reference.{type Reference}
import gleam/json.{type Json}

/// The exact input currently under consideration.
pub type ToolRequest {
  /// The actor and action reference stay fixed through revisions.
  ToolRequest(tool: ToolRef, call: ToolCall, arguments: Json)
}

/// A before-tool hook can narrow access. It cannot grant permission.
pub type BeforeTool {
  /// Continue with all outstanding requirements intact.
  AllowCall
  /// Supply only the new input. The harness owns the revision.
  RewriteCall(arguments: Json)
  /// Stop before later hooks or dispatch.
  DenyCall(message: String)
  /// Append a requirement to the current review.
  RequireApproval(Approval)
}

/// A scanner may change visible parts but never the recorded outcome.
pub type AfterTool {
  /// Preserve the original observation.
  KeepResult
  /// Replace only the parts to show the model.
  ReplaceResult(parts: List(ResultPart))
}

/// A preflight hook may narrow the input or refuse to send it.
pub type BeforeModel {
  /// Send the existing input.
  SendRequest
  /// Apply the replacement to this request only.
  SendChanged(messages: List(Message))
  /// Refuse to contact the provider.
  StopRun(reason: String)
}

/// A response check cannot replace a receipt or alter its usage.
pub type AfterModel {
  /// Continue to the remaining output checks.
  KeepResponse
  /// Stop before exposing the response.
  StopResponse(reason: String)
}

/// Advice for the harness before it compacts authorized history.
pub type BeforeCompaction {
  /// Proceed with the selected operation.
  Compact
  /// Retain this additional checked context during compaction.
  CompactKeeping(text: String)
  /// Leave the current input unchanged.
  SkipCompaction
}

/// Only a successful check carries a value. Failures are private diagnostics.
pub type HookOutcome(value) {
  /// Continue to the next required check.
  Checked(value: value)
  /// Do not continue with the original or replacement input.
  Refused(reason: String)
  /// Preserve private exception evidence for the authorized harness.
  HookCrashed(cause: Dynamic)
  /// The deadline passed before the check returned an eligible result.
  HookTimedOut
  /// The clock, scheduler or worker failed. Withhold the operation.
  HookTaskFailed
}

/// A private timer target. Never reuse it for a later check.
pub opaque type HookTask {
  HookTask(handle: #(Pid, Reference))
}

/// The trusted scheduler registers the target before execution. Both
/// callbacks refer to the same application deadline and clock.
pub type HookDeadline {
  /// Arm must return promptly and fail closed if it cannot arrange delivery.
  HookDeadline(arm: fn(HookTask) -> Result(Nil, Nil), expired: fn() -> Bool)
}

type TaskResult(value) {
  Delivered(value)
  Interrupted
  TaskFailed
}

/// Run one lifecycle adapter under the harness clock. The scheduler must
/// signal the supplied task at expiry, including while the check is blocked.
/// Only Checked can advance, subject to all remaining policy checks.
///
/// ### Interrupt a lifecycle check at the application deadline <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/hook_deadline.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/hook.{
///   type BeforeTool, type HookDeadline, type HookOutcome, type HookTask,
///   type ToolRequest, run_before_tool, run_hook_task, stop_hook_task,
/// }
///
/// pub fn timed_tool_check(
///   request: ToolRequest,
///   check: fn(ToolRequest, services) -> BeforeTool,
///   services: services,
///   deadline: HookDeadline,
/// ) -> HookOutcome(BeforeTool) {
///   run_hook_task(#(request, check, services), check_tool, deadline:)
/// }
///
/// pub fn expire_check(task: HookTask) -> Nil {
///   stop_hook_task(task)
/// }
///
/// fn check_tool(input) {
///   let #(request, check, services) = input
///   run_before_tool(request, check, services:)
/// }
/// ```
pub fn run_hook_task(
  input: input,
  check: fn(input) -> HookOutcome(value),
  deadline deadline: HookDeadline,
) -> HookOutcome(value) {
  let work = #(input, check, deadline.expired)
  handle_task(run_worker(work, execute_hook, deadline.arm, register_timer))
}

/// Signal expiry for one task. A late signal cannot target another check.
///
/// ### Interrupt a lifecycle check at the application deadline <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/hook_deadline.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/hook.{
///   type BeforeTool, type HookDeadline, type HookOutcome, type HookTask,
///   type ToolRequest, run_before_tool, run_hook_task, stop_hook_task,
/// }
///
/// pub fn timed_tool_check(
///   request: ToolRequest,
///   check: fn(ToolRequest, services) -> BeforeTool,
///   services: services,
///   deadline: HookDeadline,
/// ) -> HookOutcome(BeforeTool) {
///   run_hook_task(#(request, check, services), check_tool, deadline:)
/// }
///
/// pub fn expire_check(task: HookTask) -> Nil {
///   stop_hook_task(task)
/// }
///
/// fn check_tool(input) {
///   let #(request, check, services) = input
///   run_before_tool(request, check, services:)
/// }
/// ```
pub fn stop_hook_task(task: HookTask) -> Nil {
  stop_worker(task.handle)
}

/// Check a proposal before the ordinary authority and revision checks.
///
/// ### Check before tool work <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/before_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/hook.{
///   type BeforeTool, type HookOutcome, type ToolRequest, run_before_tool,
/// }
///
/// pub fn check_before_tool(
///   subject: ToolRequest,
///   check: fn(ToolRequest, services) -> BeforeTool,
///   services: services,
/// ) -> HookOutcome(BeforeTool) {
///   run_before_tool(subject, check, services:)
/// }
/// ```
pub fn run_before_tool(
  subject: ToolRequest,
  check: fn(ToolRequest, services) -> BeforeTool,
  services services: services,
) -> HookOutcome(BeforeTool) {
  use answer <- handle_check(subject, check, services)
  case answer {
    DenyCall(reason) -> Refused(reason)
    _ -> Checked(answer)
  }
}

/// Transform model-facing parts without altering the receipt.
///
/// ### Check after tool work <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/after_tool.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/hook.{type AfterTool, type HookOutcome, run_after_tool}
/// import dream_agent/message.{type ToolResult}
///
/// pub fn check_after_tool(
///   subject: ToolResult,
///   check: fn(ToolResult, services) -> AfterTool,
///   services: services,
/// ) -> HookOutcome(ToolResult) {
///   run_after_tool(subject, check, services:)
/// }
/// ```
pub fn run_after_tool(
  subject: ToolResult,
  check: fn(ToolResult, services) -> AfterTool,
  services services: services,
) -> HookOutcome(ToolResult) {
  use answer <- handle_check(subject, check, services)
  case answer {
    KeepResult -> Checked(subject)
    ReplaceResult(parts) -> Checked(ToolResult(..subject, parts:))
  }
}

/// Check model input before admission. Revalidate any replacement before dispatch.
///
/// ### Check before model work <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/before_model.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/hook.{type BeforeModel, type HookOutcome, run_before_model}
/// import dream_agent/provider.{type ModelRequest}
///
/// pub fn check_before_model(
///   subject: ModelRequest,
///   check: fn(ModelRequest, services) -> BeforeModel,
///   services: services,
/// ) -> HookOutcome(ModelRequest) {
///   run_before_model(subject, check, services:)
/// }
/// ```
pub fn run_before_model(
  subject: ModelRequest,
  check: fn(ModelRequest, services) -> BeforeModel,
  services services: services,
) -> HookOutcome(ModelRequest) {
  use answer <- handle_check(subject, check, services)
  handle_request(subject, answer)
}

/// Check an already recorded response before publication or tool processing.
///
/// ### Check after model work <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/after_model.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/hook.{type AfterModel, type HookOutcome, run_after_model}
/// import dream_agent/provider.{type ModelResponse}
///
/// pub fn check_after_model(
///   subject: ModelResponse,
///   check: fn(ModelResponse, services) -> AfterModel,
///   services: services,
/// ) -> HookOutcome(ModelResponse) {
///   run_after_model(subject, check, services:)
/// }
/// ```
pub fn run_after_model(
  subject: ModelResponse,
  check: fn(ModelResponse, services) -> AfterModel,
  services services: services,
) -> HookOutcome(ModelResponse) {
  use answer <- handle_check(subject, check, services)
  case answer {
    KeepResponse -> Checked(subject)
    StopResponse(reason) -> Refused(reason)
  }
}

/// Ask for compaction advice on history authorized for this audience.
///
/// ### Check before compaction work <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/before_compaction.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/hook.{
///   type BeforeCompaction, type HookOutcome, run_before_compaction,
/// }
/// import dream_agent/message.{type Message}
///
/// pub fn check_before_compaction(
///   subject: List(Message),
///   check: fn(List(Message), services) -> BeforeCompaction,
///   services: services,
/// ) -> HookOutcome(BeforeCompaction) {
///   run_before_compaction(subject, check, services:)
/// }
/// ```
pub fn run_before_compaction(
  subject: List(Message),
  check: fn(List(Message), services) -> BeforeCompaction,
  services services: services,
) -> HookOutcome(BeforeCompaction) {
  use answer <- handle_check(subject, check, services)
  Checked(answer)
}

fn handle_request(
  subject: ModelRequest,
  answer: BeforeModel,
) -> HookOutcome(ModelRequest) {
  case answer {
    SendRequest -> Checked(subject)
    SendChanged(messages) -> Checked(ModelRequest(..subject, messages:))
    StopRun(reason) -> Refused(reason)
  }
}

fn handle_check(
  subject: a,
  check: fn(a, b) -> c,
  services: b,
  next: fn(c) -> HookOutcome(d),
) -> HookOutcome(d) {
  case run_check(check, subject, services) {
    Ok(value) -> next(value)
    Error(cause) -> HookCrashed(cause)
  }
}

@external(erlang, "dream_agent_hook_ffi", "run")
fn run_check(
  check: fn(a, b) -> c,
  subject: a,
  services: b,
) -> Result(c, Dynamic)

fn handle_task(task) {
  case task {
    Delivered(outcome) -> outcome
    Interrupted -> HookTimedOut
    TaskFailed -> HookTaskFailed
  }
}

fn execute_hook(work) {
  let #(input, check, expired) = work
  case expired() {
    True -> HookTimedOut
    False -> check_finish(check(input), expired)
  }
}

fn check_finish(outcome, expired) {
  case expired() {
    True -> HookTimedOut
    False -> outcome
  }
}

fn register_timer(arm, handle) {
  arm(HookTask(handle))
}

@external(erlang, "dream_agent_model_task_ffi", "run")
fn run_worker(
  input: a,
  execute: fn(a) -> b,
  arm: fn(HookTask) -> Result(Nil, Nil),
  register: fn(fn(HookTask) -> Result(Nil, Nil), #(Pid, Reference)) ->
    Result(Nil, Nil),
) -> TaskResult(b)

@external(erlang, "dream_agent_model_task_ffi", "stop")
fn stop_worker(handle: #(Pid, Reference)) -> Nil
