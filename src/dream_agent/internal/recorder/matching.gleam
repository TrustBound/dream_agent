//// Compare protected fields only. Diagnostics describe positions, never data.

import dream_agent/internal/recorder/recording.{tool_to_json}
import dream_agent/message.{type Message, build_json}
import dream_agent/outcome.{type Reason, RecordingMismatch}
import dream_agent/protection.{type Secrets}
import dream_agent/provider.{type ToolDefinition}
import gleam/int.{to_string}
import gleam/json.{type Json}
import gleam/list.{length, try_map}
import gleam/result.{try}

pub type Origin {
  Saved
  Incoming
}

pub opaque type Key {
  Key(messages: List(Component), tools: List(Component))
}

type Component

type Difference {
  Difference(count: Int, field: String)
}

type Candidate {
  Candidate(index: Int, difference: Difference)
}

pub fn create_key(
  messages: List(Message),
  tools: List(ToolDefinition),
  secrets: Secrets,
  origin: Origin,
) -> Result(Key, Nil) {
  // The list callbacks take one element and share this recorder's filter.
  use history <- try(
    try_map(messages, apply_filter(_, build_json, secrets, origin)),
  )
  use available <- try(
    try_map(tools, apply_filter(_, tool_to_json, secrets, origin)),
  )
  Ok(Key(history, available))
}

pub fn create_mismatch(
  actual: Key,
  expected: Key,
  remaining: List(Key),
  position: Int,
) -> Reason {
  let first = Candidate(position, compare_keys(actual, expected))
  let nearest = find_nearest(remaining, actual, position + 1, first)
  RecordingMismatch(format_candidate(first), format_candidate(nearest))
}

fn apply_filter(
  value: value,
  encode: fn(value) -> Json,
  secrets: Secrets,
  origin: Origin,
) -> Result(Component, Nil) {
  build_component(json.to_string(encode(value)), secrets, origin)
}

fn find_nearest(
  remaining: List(Key),
  actual: Key,
  position: Int,
  best: Candidate,
) -> Candidate {
  case remaining {
    [] -> best
    [key, ..rest] ->
      find_nearest(
        rest,
        actual,
        position + 1,
        compare_candidates(best, Candidate(position, compare_keys(actual, key))),
      )
  }
}

fn compare_candidates(first: Candidate, next: Candidate) -> Candidate {
  case next.difference.count < first.difference.count {
    True -> next
    False -> first
  }
}

fn format_candidate(item: Candidate) -> String {
  let label = "exchange " <> to_string(item.index)
  case item.difference.count {
    0 -> label <> " matches"
    _ -> label <> " differs at " <> item.difference.field
  }
}

fn compare_keys(actual: Key, expected: Key) -> Difference {
  let messages =
    compare_fields(
      actual.messages,
      expected.messages,
      "message ",
      1,
      Difference(0, ""),
    )
  compare_fields(actual.tools, expected.tools, "tool ", 1, messages)
}

fn compare_fields(
  actual: List(Component),
  expected: List(Component),
  field: String,
  index: Int,
  total: Difference,
) -> Difference {
  case actual, expected {
    [], [] -> total
    [], extra -> add_difference(total, field, index, length(extra))
    extra, [] -> add_difference(total, field, index, length(extra))
    [received, ..more], [saved, ..rest] if received == saved ->
      compare_fields(more, rest, field, index + 1, total)
    [_, ..more], [_, ..rest] ->
      compare_fields(
        more,
        rest,
        field,
        index + 1,
        add_difference(total, field, index, 1),
      )
  }
}

fn add_difference(
  total: Difference,
  field: String,
  index: Int,
  count: Int,
) -> Difference {
  case total.count {
    0 -> Difference(count, field <> to_string(index))
    _ -> Difference(total.count + count, total.field)
  }
}

@external(erlang, "dream_agent_recording_ffi", "build_component")
fn build_component(
  document: String,
  secrets: Secrets,
  origin: Origin,
) -> Result(Component, Nil)
