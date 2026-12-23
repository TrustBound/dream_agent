//// Make a private summary from a caller-selected authorized prefix.
//// The harness selects the boundary, model, admission system and store.

import dream_agent/action.{type AttemptId}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/history.{
  type Entry, type History, type Source, Derived, Input, Source, Sourced,
  get_messages, get_sources,
}
import dream_agent/message.{type AssistantPart, AssistantText, Notice, Reasoning}
import dream_agent/outcome.{HistoryDenied}
import dream_agent/provider.{
  type Admission, type AttemptResult, type CachePolicy, type Effort,
  type InstructionBlock, type Model, type ModelEvent, type ModelReceipt,
  type ModelRequest, type Provider, EndOfTurn, ModelAttempt, ModelReceived,
  ModelRequest, Recorded, ServerContext, run_attempt,
}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}
import gleam/list.{all, contains, reverse, try_fold}
import gleam/option.{None}
import gleam/result.{try}
import gleam/string.{concat}

/// The harness runs this check before any model dispatch. Retained text
/// must come from the authorized prefix and travel with its source.
pub type BeforeCompaction {
  /// Summarize the authorized prefix.
  Compact
  /// Preserve a fact even if the summarizer omits it.
  CompactKeeping(text: String, source: Source)
  /// Leave the journal and budget untouched.
  SkipCompaction
}

/// Model and accounting inputs supplied by the caller. Use a stable
/// summarization instruction with no additional private history.
pub type SummaryRequest {
  /// Allocate a fresh attempt and distinct envelope and part identifiers.
  SummaryRequest(
    attempt: AttemptId,
    reference: String,
    model: Model,
    instructions: List(InstructionBlock),
    effort: Effort,
    max_output_tokens: Int,
    cache: CachePolicy,
    cache_key: String,
    envelope: Source,
    part: Source,
  )
}

/// A compaction step for the journal. The entry contains all source links.
pub type SummaryWrite {
  /// Use the attempt ID to link the committed model receipt.
  SummaryWrite(attempt: AttemptId, message_id: String, entry: Entry)
}

/// Application integrations for the current turn.
pub type SummaryDriver(turn, budget) {
  /// Recheck source access and commit the step and removable body together.
  SummaryDriver(
    before_compaction: fn(History) ->
      Result(BeforeCompaction, Error(AgentError)),
    provider: Provider,
    admission: Admission(turn, budget),
    events: Subject(ModelEvent),
    save: fn(SummaryWrite) -> Result(Nil, Error(AgentError)),
  )
}

/// Private evidence for recovery. Reauthorize stored entries before reuse.
pub type SummaryResult(budget) {
  /// No eligible input, or the hook declined compaction.
  SkippedSummary
  /// No settled model receipt. Preserve any uncertainty for reconciliation.
  UnsettledSummary(attempt: AttemptResult(budget))
  /// Incomplete, empty or unsafe output cannot become a summary.
  UnusableSummary(receipt: ModelReceipt)
  /// The model call settled but the journal write failed. Recover by attempt ID.
  UnstoredSummary(write: SummaryWrite, error: Error(AgentError))
  /// The store acknowledged the compaction step.
  StoredSummary(write: SummaryWrite)
}

type Binding {
  Binding(inputs: List(Source), kept: String)
}

type Summary(budget) =
  Result(SummaryResult(budget), Error(AgentError))

/// Run the hook, dispatch through the existing budget gate, and write
/// a derived notice. Never replace the original evidence.
///
/// ### Summarize a selected prefix <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/summarize_prefix.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type History}
/// import dream_agent/summary.{
///   type SummaryDriver, type SummaryRequest, type SummaryResult, run_summary,
/// }
/// import dream_errors.{type Error}
///
/// pub fn summarize_prefix(
///   prefix: History,
///   job: SummaryRequest,
///   driver: SummaryDriver(turn, budget),
/// ) -> Result(SummaryResult(budget), Error(AgentError)) {
///   run_summary(prefix, job, driver)
/// }
/// ```
pub fn run_summary(
  history: History,
  request: SummaryRequest,
  driver: SummaryDriver(turn, budget),
) -> Result(SummaryResult(budget), Error(AgentError)) {
  case get_sources(history) {
    [] -> Ok(SkippedSummary)
    inputs -> start_summary(history, request, driver, inputs)
  }
}

fn start_summary(
  history: History,
  request: SummaryRequest,
  driver: SummaryDriver(turn, budget),
  inputs: List(Source),
) -> Summary(budget) {
  use choice <- try(driver.before_compaction(history))
  case choice {
    SkipCompaction -> Ok(SkippedSummary)
    _ -> run_model(history, request, driver, inputs, choice)
  }
}

fn run_model(
  history: History,
  request: SummaryRequest,
  driver: SummaryDriver(turn, budget),
  inputs: List(Source),
  choice: BeforeCompaction,
) -> Summary(budget) {
  use Nil <- try(validate_target(request, inputs))
  use text <- try(get_retained_text(choice, inputs))
  let attempt = ModelAttempt(request.attempt, build_request(history, request))
  let result =
    run_attempt(
      attempt,
      driver.provider,
      driver.admission,
      events: driver.events,
    )
  Ok(handle_attempt(result, request, driver, Binding(inputs, text)))
}

fn validate_target(
  request: SummaryRequest,
  inputs: List(Source),
) -> Result(Nil, Error(AgentError)) {
  let target = request.envelope
  let valid = all(inputs, is_input(_, target, request.part))
  case valid, request.part.item != target.item {
    True, True -> validate_step(target, request.part)
    _, _ -> Error(create_denial("Invalid summary source identity"))
  }
}

fn is_input(source: Source, envelope: Source, part: Source) -> Bool {
  source.organization == envelope.organization
  && is_distinct(source, envelope, part)
}

fn is_distinct(source: Source, envelope: Source, part: Source) -> Bool {
  source != envelope && source != part
}

fn validate_step(
  envelope: Source,
  part: Source,
) -> Result(Nil, Error(AgentError)) {
  case Source(..envelope, item: part.item) == part {
    True -> Ok(Nil)
    False -> Error(create_denial("Summary body belongs to another step"))
  }
}

fn get_retained_text(
  choice: BeforeCompaction,
  inputs: List(Source),
) -> Result(String, Error(AgentError)) {
  case choice {
    CompactKeeping(text, source) -> require_source(text, source, inputs)
    _ -> Ok("")
  }
}

fn require_source(
  text: String,
  source: Source,
  inputs: List(Source),
) -> Result(String, Error(AgentError)) {
  case contains(inputs, source) {
    True -> Ok("\n" <> text)
    False -> Error(create_denial("Unverified hook source"))
  }
}

fn create_denial(reason: String) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, HistoryDenied(reason)))
}

fn build_request(history: History, request: SummaryRequest) -> ModelRequest {
  ModelRequest(
    reference: request.reference,
    model: request.model,
    instructions: request.instructions,
    messages: get_messages(history),
    tools: [],
    output: None,
    effort: request.effort,
    max_output_tokens: request.max_output_tokens,
    cache: request.cache,
    cache_key: request.cache_key,
    context: ServerContext(False, False),
    state: None,
  )
}

fn handle_attempt(
  result: AttemptResult(budget),
  request: SummaryRequest,
  driver: SummaryDriver(turn, budget),
  binding: Binding,
) -> SummaryResult(budget) {
  case result {
    Recorded(ModelReceived(_, receipt)) ->
      handle_receipt(receipt, request, driver, binding)
    _ -> UnsettledSummary(result)
  }
}

fn handle_receipt(
  receipt: ModelReceipt,
  request: SummaryRequest,
  driver: SummaryDriver(turn, budget),
  binding: Binding,
) -> SummaryResult(budget) {
  case receipt.response.stop {
    EndOfTurn -> handle_parts(receipt, request, driver, binding)
    _ -> UnusableSummary(receipt)
  }
}

fn handle_parts(
  receipt: ModelReceipt,
  request: SummaryRequest,
  driver: SummaryDriver(turn, budget),
  binding: Binding,
) -> SummaryResult(budget) {
  case try_fold(receipt.response.parts, [], add_text) {
    Error(Nil) -> UnusableSummary(receipt)
    Ok(parts) ->
      save_text(concat(reverse(parts)), receipt, request, driver, binding)
  }
}

fn add_text(
  texts: List(String),
  part: AssistantPart,
) -> Result(List(String), Nil) {
  case part {
    AssistantText(text) -> Ok([text, ..texts])
    Reasoning(_, _) -> Ok(texts)
    _ -> Error(Nil)
  }
}

fn save_text(
  text: String,
  receipt: ModelReceipt,
  request: SummaryRequest,
  driver: SummaryDriver(turn, budget),
  binding: Binding,
) -> SummaryResult(budget) {
  case text {
    "" -> UnusableSummary(receipt)
    _ ->
      save_summary(text, receipt.response.message_id, request, driver, binding)
  }
}

fn save_summary(
  text: String,
  message_id: String,
  request: SummaryRequest,
  driver: SummaryDriver(turn, budget),
  binding: Binding,
) -> SummaryResult(budget) {
  let body = Notice("summary", text <> binding.kept)
  let part = Sourced(Derived(request.part, binding.inputs), body)
  let entry = Input(Derived(request.envelope, binding.inputs), [part])
  let write = SummaryWrite(request.attempt, message_id, entry)
  case driver.save(write) {
    Ok(Nil) -> StoredSummary(write)
    Error(reason) -> UnstoredSummary(write, reason)
  }
}
