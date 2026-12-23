//// Check complete, unambiguous tool exchanges before encoding a provider request.

import dream_agent/failure.{
  type ProviderFailure, InvalidRequest, InvalidToolCorrelation,
}
import dream_agent/message.{type AssistantPart, type ToolResult, ToolUse}
import gleam/dict.{type Dict, delete, get, insert, is_empty, new, size}
import gleam/list.{filter_map, fold, length, try_fold}
import gleam/result.{try}

pub type Pending =
  Dict(String, String)

pub fn require_complete(pending: Pending) -> Result(Nil, ProviderFailure) {
  case is_empty(pending) {
    True -> Ok(Nil)
    False -> Error(InvalidRequest(InvalidToolCorrelation))
  }
}

pub fn get_calls(
  parts: List(AssistantPart),
) -> Result(Pending, ProviderFailure) {
  build_calls(filter_map(parts, find_call))
}

pub fn build_calls(
  calls: List(#(String, String)),
) -> Result(Pending, ProviderFailure) {
  let pending = fold(calls, new(), add_call)
  case size(pending) == length(calls) {
    False -> Error(InvalidRequest(InvalidToolCorrelation))
    True -> Ok(pending)
  }
}

pub fn apply_results(
  pending: Pending,
  results: List(ToolResult),
) -> Result(Pending, ProviderFailure) {
  case results {
    [] -> Error(InvalidRequest(InvalidToolCorrelation))
    _ -> validate_results(pending, results)
  }
}

fn validate_results(
  pending: Pending,
  results: List(ToolResult),
) -> Result(Pending, ProviderFailure) {
  use remaining <- try(try_fold(results, pending, remove_call))
  use Nil <- try(require_complete(remaining))
  Ok(remaining)
}

fn find_call(part: AssistantPart) -> Result(#(String, String), Nil) {
  case part {
    ToolUse(id, name, _) -> Ok(#(id, name))
    _ -> Error(Nil)
  }
}

fn add_call(pending: Pending, call: #(String, String)) -> Pending {
  insert(pending, call.0, call.1)
}

fn remove_call(
  pending: Pending,
  result: ToolResult,
) -> Result(Dict(String, String), ProviderFailure) {
  case get(pending, result.call_id) == Ok(result.name) {
    True -> Ok(delete(pending, result.call_id))
    False -> Error(InvalidRequest(InvalidToolCorrelation))
  }
}
