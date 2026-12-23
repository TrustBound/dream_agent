//// Shrink one freshly authorized model input. Never edit journal entries,
//// committed effects, or the history used to recover a turn.

import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  type ConfigFault, InvalidRecentCount, InvalidTokenMeasurement,
  InvalidTokenThreshold,
}
import dream_agent/history.{type History, get_messages}
import dream_agent/message.{
  type Message, type ResultPart, type ToolResult, ResultText, ToolResult,
  ToolResultMessage,
}
import dream_agent/outcome.{ConfigInvalid}
import dream_errors.{type Error}
import gleam/list.{append, fold, length, map, reverse, try_each, try_fold}
import gleam/option.{None}
import gleam/result.{try}
import gleam/set.{type Set, contains, insert, new}

/// A caller-selected transformation of model input.
pub opaque type Compaction {
  /// Both the trigger and the protected suffix belong to the harness.
  ClearToolResults(
    when_over_tokens: Int,
    keep_recent: Int,
    keep_tools: Set(String),
  )
}

/// Count the model input with the harness's tokenizer and request context.
pub type TokenCounter =
  fn(List(Message)) -> Result(Int, Error(AgentError))

type Plan {
  Plan(rule: Compaction, measure: TokenCounter)
}

type Scan {
  Scan(plan: Plan, count: Int)
}

type Batch {
  Batch(earlier: List(Message), before: List(ToolResult), after: List(Message))
}

type View =
  Result(List(Message), Error(AgentError))

/// Replace old observations with a marker only while above the given threshold.
/// The most recent results are counted across all tools in conversation order.
///
/// ### Project a shorter context <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/smaller_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, compact, get_compactions}
/// import dream_agent/compaction.{
///   type TokenCounter, add_protected_tool, apply_compactions,
///   create_result_compaction, validate_compactions,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type History}
/// import dream_agent/message.{type Message}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn smaller_input(
///   history: History,
///   agent: Agent(services, input, output),
///   threshold: Int,
///   recent: Int,
///   protected_tool: String,
///   measure: TokenCounter,
/// ) -> Result(List(Message), Error(AgentError)) {
///   let rule =
///     create_result_compaction(when_over_tokens: threshold, keep_recent: recent)
///     |> add_protected_tool(protected_tool)
///   let rules = agent |> compact(rule) |> get_compactions
///   use Nil <- try(validate_compactions(rules))
///   apply_compactions(history, rules, count_tokens: measure)
/// }
/// ```
pub fn create_result_compaction(
  when_over_tokens threshold: Int,
  keep_recent recent: Int,
) -> Compaction {
  ClearToolResults(threshold, recent, new())
}

/// Protect all observations of a named tool. Repeat for additional tools.
///
/// ### Project a shorter context <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/smaller_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, compact, get_compactions}
/// import dream_agent/compaction.{
///   type TokenCounter, add_protected_tool, apply_compactions,
///   create_result_compaction, validate_compactions,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type History}
/// import dream_agent/message.{type Message}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn smaller_input(
///   history: History,
///   agent: Agent(services, input, output),
///   threshold: Int,
///   recent: Int,
///   protected_tool: String,
///   measure: TokenCounter,
/// ) -> Result(List(Message), Error(AgentError)) {
///   let rule =
///     create_result_compaction(when_over_tokens: threshold, keep_recent: recent)
///     |> add_protected_tool(protected_tool)
///   let rules = agent |> compact(rule) |> get_compactions
///   use Nil <- try(validate_compactions(rules))
///   apply_compactions(history, rules, count_tokens: measure)
/// }
/// ```
pub fn add_protected_tool(rule: Compaction, name: String) -> Compaction {
  ClearToolResults(..rule, keep_tools: insert(rule.keep_tools, name))
}

/// Validate the configured counts independently of a model call.
///
/// ### Project a shorter context <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/smaller_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, compact, get_compactions}
/// import dream_agent/compaction.{
///   type TokenCounter, add_protected_tool, apply_compactions,
///   create_result_compaction, validate_compactions,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type History}
/// import dream_agent/message.{type Message}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn smaller_input(
///   history: History,
///   agent: Agent(services, input, output),
///   threshold: Int,
///   recent: Int,
///   protected_tool: String,
///   measure: TokenCounter,
/// ) -> Result(List(Message), Error(AgentError)) {
///   let rule =
///     create_result_compaction(when_over_tokens: threshold, keep_recent: recent)
///     |> add_protected_tool(protected_tool)
///   let rules = agent |> compact(rule) |> get_compactions
///   use Nil <- try(validate_compactions(rules))
///   apply_compactions(history, rules, count_tokens: measure)
/// }
/// ```
pub fn validate_compactions(
  rules: List(Compaction),
) -> Result(Nil, Error(AgentError)) {
  try_each(rules, validate_rule)
}

/// Apply the rules in order. Recount after each replacement so a change in
/// tokenization cannot cause later results to be cleared unnecessarily.
///
/// ### Project a shorter context <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/smaller_input.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/agent.{type Agent, compact, get_compactions}
/// import dream_agent/compaction.{
///   type TokenCounter, add_protected_tool, apply_compactions,
///   create_result_compaction, validate_compactions,
/// }
/// import dream_agent/error.{type AgentError}
/// import dream_agent/history.{type History}
/// import dream_agent/message.{type Message}
/// import dream_errors.{type Error}
/// import gleam/result.{try}
///
/// pub fn smaller_input(
///   history: History,
///   agent: Agent(services, input, output),
///   threshold: Int,
///   recent: Int,
///   protected_tool: String,
///   measure: TokenCounter,
/// ) -> Result(List(Message), Error(AgentError)) {
///   let rule =
///     create_result_compaction(when_over_tokens: threshold, keep_recent: recent)
///     |> add_protected_tool(protected_tool)
///   let rules = agent |> compact(rule) |> get_compactions
///   use Nil <- try(validate_compactions(rules))
///   apply_compactions(history, rules, count_tokens: measure)
/// }
/// ```
pub fn apply_compactions(
  history: History,
  rules: List(Compaction),
  count_tokens measure: TokenCounter,
) -> Result(List(Message), Error(AgentError)) {
  use Nil <- try(validate_compactions(rules))
  try_fold(map(rules, Plan(_, measure)), get_messages(history), apply_rule)
}

fn validate_rule(rule: Compaction) -> Result(Nil, Error(AgentError)) {
  case rule.when_over_tokens < 0, rule.keep_recent < 0 {
    True, _ -> Error(create_error(InvalidTokenThreshold(rule.when_over_tokens)))
    False, True -> Error(create_error(InvalidRecentCount(rule.keep_recent)))
    False, False -> Ok(Nil)
  }
}

fn create_error(reason: ConfigFault) -> Error(AgentError) {
  agent_error_to_dream_error(AgentError(None, None, ConfigInvalid(reason)))
}

fn apply_rule(messages: List(Message), plan: Plan) -> View {
  let eligible = fold(messages, 0, count_results) - plan.rule.keep_recent
  case eligible > 0 {
    False -> Ok(messages)
    True -> start_scan(messages, eligible, plan)
  }
}

fn count_results(total: Int, message: Message) -> Int {
  case message {
    ToolResultMessage(results) -> total + length(results)
    _ -> total
  }
}

fn start_scan(messages: List(Message), eligible: Int, plan: Plan) -> View {
  use count <- try(count_tokens(messages, plan))
  case count > plan.rule.when_over_tokens {
    False -> Ok(messages)
    True -> walk_messages([], messages, eligible, Scan(plan, count))
  }
}

fn count_tokens(
  messages: List(Message),
  plan: Plan,
) -> Result(Int, Error(AgentError)) {
  use count <- try(plan.measure(messages))
  case count < 0 {
    True -> Error(create_error(InvalidTokenMeasurement(count)))
    False -> Ok(count)
  }
}

// Walk by position. Call IDs can recur across turns. A protected result
// still occupies its original position in the global suffix.
fn walk_messages(
  earlier: List(Message),
  messages: List(Message),
  eligible: Int,
  scan: Scan,
) -> View {
  case messages {
    [] -> Ok(reverse(earlier))
    [ToolResultMessage(results), ..rest] ->
      walk_results(Batch(earlier, [], rest), results, eligible, scan)
    [message, ..rest] ->
      walk_messages([message, ..earlier], rest, eligible, scan)
  }
}

fn walk_results(
  batch: Batch,
  results: List(ToolResult),
  eligible: Int,
  scan: Scan,
) -> View {
  case results {
    [] ->
      walk_messages(
        [ToolResultMessage(reverse(batch.before)), ..batch.earlier],
        batch.after,
        eligible,
        scan,
      )
    [_, ..] if eligible == 0 -> Ok(build_messages(batch, results))
    [result, ..rest] -> handle_result(batch, result, rest, eligible - 1, scan)
  }
}

fn handle_result(
  batch: Batch,
  result: ToolResult,
  rest: List(ToolResult),
  remaining: Int,
  scan: Scan,
) -> View {
  case is_protected(result, scan.plan.rule) {
    True -> apply_progress(batch, result, rest, remaining, scan)
    False -> apply_marker(batch, result, rest, remaining, scan)
  }
}

fn get_marker() -> List(ResultPart) {
  [ResultText("Tool result cleared from model context.")]
}

fn is_protected(result: ToolResult, rule: Compaction) -> Bool {
  contains(rule.keep_tools, result.name) || is_empty_result(result.parts)
}

fn is_empty_result(parts: List(ResultPart)) -> Bool {
  parts == [] || parts == get_marker()
}

fn apply_marker(
  batch: Batch,
  result: ToolResult,
  rest: List(ToolResult),
  remaining: Int,
  scan: Scan,
) -> View {
  let cleared = ToolResult(..result, parts: get_marker())
  let messages = build_messages(batch, [cleared, ..rest])
  use count <- try(count_tokens(messages, scan.plan))
  case count > scan.count {
    True -> apply_progress(batch, result, rest, remaining, scan)
    False ->
      handle_change(batch, cleared, rest, remaining, Scan(scan.plan, count))
  }
}

fn handle_change(
  batch: Batch,
  cleared: ToolResult,
  rest: List(ToolResult),
  remaining: Int,
  scan: Scan,
) -> View {
  case scan.count > scan.plan.rule.when_over_tokens {
    False -> Ok(build_messages(batch, [cleared, ..rest]))
    True -> apply_progress(batch, cleared, rest, remaining, scan)
  }
}

fn apply_progress(
  batch: Batch,
  result: ToolResult,
  rest: List(ToolResult),
  remaining: Int,
  scan: Scan,
) -> View {
  walk_results(
    Batch(..batch, before: [result, ..batch.before]),
    rest,
    remaining,
    scan,
  )
}

fn build_messages(batch: Batch, rest: List(ToolResult)) -> List(Message) {
  let group = ToolResultMessage(append(reverse(batch.before), rest))
  append(reverse(batch.earlier), [group, ..batch.after])
}
