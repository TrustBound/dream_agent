//// Explicit per-process heap accounting for managed runs, tools and named
//// application functions. A worker can exceed the requested size between
//// collections. The harness owns any independent termination evidence.

import dream_agent/limit.{MemoryLimit}
import dream_agent/outcome.{type Outcome, StoppedAtLimit}
import gleam/erlang/process.{type Pid}
import gleam/option.{type Option, None, Some, unwrap}

/// Exact units. A VM word follows the internal word size of the current node.
pub type MemorySize {
  /// Bytes, exactly divisible by a VM word.
  Bytes(count: Int)
  /// Binary mebibytes.
  Mebibytes(count: Int)
  /// VM heap words.
  HeapWords(count: Int)
}

/// Construct on the execution node after validating its heap settings.
pub opaque type MemoryBudget {
  MemoryBudget(words: Int)
}

/// Evidence about one exact worker from the trusted harness.
pub type Termination {
  /// A matching heap enforcement event was recorded.
  HeapStopped
  /// A matching cancellation event was recorded.
  Cancelled
  /// A kill signal alone cannot establish a cause.
  Unconfirmed
}

/// Every managed invocation inherits an explicit budget or overrides it.
pub type WorkerPolicy {
  /// Leave evidence absent if the harness cannot confirm the cause.
  WorkerPolicy(budget: MemoryBudget, evidence: Option(fn(Pid) -> Termination))
}

/// Preserve ambiguous outcomes for reconciliation.
pub type WorkerStop {
  /// Correlated heap enforcement.
  MemoryExceeded(words: Int)
  /// Correlated cancellation.
  WorkerCancelled
  /// No conclusive evidence for a kill.
  WorkerKilled
  /// The callback did not produce an answer.
  WorkerFailed
}

/// Result observed by the run owner outside the capped process.
pub type RunProcess(value, failure) {
  /// The callback returned normally.
  Returned(value)
  /// A confirmed memory stop was committed. Leave the run closed.
  SavedStop(Outcome)
  /// Reconcile the exact stop before any further admission.
  UnsavedStop(Outcome, failure)
  /// A cancellation, unknown kill or callback failure needs separate handling.
  Interrupted(WorkerStop)
}

type Exit {
  Killed(Pid)
  Failed
}

/// Check an exact positive allowance on the execution node. Return None for partial words and unsupported heap sizes.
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
pub fn create_memory_budget(size: MemorySize) -> Option(MemoryBudget) {
  let bytes = get_bytes(size)
  let width = get_word_size()
  case bytes % width == 0 {
    True -> validate_words(bytes / width)
    False -> None
  }
}

/// Run a named application function under the selected budget. Keep the original call identity in the harness journal and reconcile failures before retrying.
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
pub fn run_application(
  input: input,
  operation operation: fn(input) -> output,
  policy policy: WorkerPolicy,
  override override: Option(MemoryBudget),
) -> Result(output, WorkerStop) {
  let words = get_worker_words(policy, override)
  case run_worker(words, operation, input) {
    Ok(value) -> Ok(value)
    Error(reason) -> Error(get_stop(reason, policy, words))
  }
}

/// Execute under a separate run budget. Bind save to the original run,
/// instance, version and lease. Confirm only after the transaction commits.
/// Never charge this stop to the unexpected crash counter.
///
/// ### Drive a run under its own memory budget <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/run_memory.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/outcome.{type Outcome}
/// import dream_agent/worker.{
///   type MemoryBudget, type RunProcess, type Termination, run_process,
/// }
/// import gleam/erlang/process.{type Pid}
/// import gleam/option.{type Option}
///
/// pub fn drive(
///   input: input,
///   step: fn(input) -> value,
///   budget: MemoryBudget,
///   evidence: Option(fn(Pid) -> Termination),
///   save: fn(Outcome) -> Result(Nil, failure),
/// ) -> RunProcess(value, failure) {
///   run_process(input, operation: step, max_run_memory: budget, evidence:, save:)
/// }
/// ```
pub fn run_process(
  input: input,
  operation operation: fn(input) -> value,
  max_run_memory allowance: MemoryBudget,
  evidence evidence: Option(fn(Pid) -> Termination),
  save save: fn(Outcome) -> Result(Nil, failure),
) -> RunProcess(value, failure) {
  let policy = WorkerPolicy(allowance, evidence)
  let result = run_application(input, operation:, policy:, override: None)
  get_process_result(result, save)
}

fn get_process_result(result, save) {
  case result {
    Ok(value) -> Returned(value)
    Error(MemoryExceeded(words)) -> save_memory_stop(words, save)
    Error(other) -> Interrupted(other)
  }
}

fn save_memory_stop(words, save) {
  let outcome = StoppedAtLimit(MemoryLimit(words))
  case save(outcome) {
    Ok(Nil) -> SavedStop(outcome)
    Error(problem) -> UnsavedStop(outcome, problem)
  }
}

fn get_bytes(size) {
  case size {
    Bytes(count) -> count
    Mebibytes(count) -> count * 1_048_576
    HeapWords(count) -> count * get_word_size()
  }
}

fn validate_words(words) {
  case is_valid_heap(words) {
    True -> Some(MemoryBudget(words))
    False -> None
  }
}

@internal
pub fn get_worker_words(
  policy: WorkerPolicy,
  override: Option(MemoryBudget),
) -> Int {
  unwrap(override, policy.budget).words
}

@internal
pub fn get_termination(
  policy: WorkerPolicy,
  worker: Pid,
  words: Int,
) -> WorkerStop {
  case get_evidence(policy.evidence, worker) {
    HeapStopped -> MemoryExceeded(words)
    Cancelled -> WorkerCancelled
    Unconfirmed -> WorkerKilled
  }
}

fn get_stop(reason, policy, words) {
  case reason {
    Killed(pid) -> get_termination(policy, pid, words)
    Failed -> WorkerFailed
  }
}

@external(erlang, "dream_agent_memory_ffi", "run")
fn run_worker(
  words: Int,
  operation: fn(input) -> output,
  input: input,
) -> Result(output, Exit)

@external(erlang, "dream_agent_memory_ffi", "evidence")
fn get_evidence(
  lookup: Option(fn(Pid) -> Termination),
  worker: Pid,
) -> Termination

@external(erlang, "dream_agent_memory_ffi", "word_size")
fn get_word_size() -> Int

@external(erlang, "dream_agent_memory_ffi", "valid_heap")
@internal
pub fn is_valid_heap(words: Int) -> Bool
