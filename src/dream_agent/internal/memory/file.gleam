//// Validate virtual memory keys before storage. No host filesystem access.

import gleam/bit_array.{byte_size, from_string}
import gleam/list.{all, drop, length, split as split_lines}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}
import gleam/string.{
  contains, ends_with, from_utf_codepoints, is_empty, join, split, split_once,
  to_utf_codepoints,
}
import gleam/uri.{percent_decode}

pub opaque type FileCap {
  FileCap(bytes: Int)
}

pub opaque type FilePath {
  FilePath(value: String)
}

pub type Placement {
  Beginning
  AfterLine(number: Int)
}

pub type Change {
  Create(text: String)
  Replace(original: String, replacement: String)
  Insert(placement: Placement, text: String)
}

pub type Fault {
  OutsideMemory
  TooLarge
  AlreadyExists
  NotFound
  MissingText
  AmbiguousText
  InvalidLine
}

pub fn create_file_cap(bytes: Int) -> Option(FileCap) {
  case bytes > 0 {
    True -> Some(FileCap(bytes))
    False -> None
  }
}

pub fn parse_file_path(path: String) -> Result(FilePath, Fault) {
  case path {
    "/memories/" <> rest -> validate_segments(path, split(rest, "/"))
    _ -> Error(OutsideMemory)
  }
}

pub fn get_path(path: FilePath) -> String {
  path.value
}

pub fn apply_change(
  current: Option(String),
  change: Change,
  cap: FileCap,
) -> Result(String, Fault) {
  use value <- try(build_text(current, change))
  case byte_size(from_string(value)) <= cap.bytes {
    True -> Ok(value)
    False -> Error(TooLarge)
  }
}

fn validate_segments(path, segments) {
  case all(segments, is_valid_segment) {
    True -> Ok(FilePath(path))
    False -> Error(OutsideMemory)
  }
}

fn is_valid_segment(segment) -> Bool {
  case segment {
    "" | "." | ".." -> False
    _ -> is_safe_text(segment) && is_safe_encoding(segment)
  }
}

fn is_safe_text(segment) -> Bool {
  !contains(segment, "/") && is_plain_segment(segment)
}

fn is_plain_segment(segment) -> Bool {
  !contains(segment, "\\") && !contains(segment, "\u{0}")
}

// A second decoder must never turn a literal key into a traversal.
// Each percent-decoding step must shorten the byte representation.
fn is_safe_encoding(segment) -> Bool {
  case contains(segment, "%") {
    False -> True
    True -> validate_decoded(segment, percent_decode(segment))
  }
}

fn validate_decoded(segment, decoded) {
  case decoded {
    Error(Nil) -> False
    Ok(value) ->
      byte_size(from_string(value)) < byte_size(from_string(segment))
      && is_valid_segment(value)
  }
}

fn build_text(current, change) {
  case current, change {
    None, Create(value) -> Ok(value)
    Some(_), Create(_) -> Error(AlreadyExists)
    None, _ -> Error(NotFound)
    Some(text), Replace(old, new) -> apply_replacement(text, old, new)
    Some(text), Insert(position, addition) ->
      apply_insertion(text, position, addition)
  }
}

fn apply_replacement(text, old, new) {
  case is_empty(old) {
    True -> Error(MissingText)
    False -> apply_match(split_once(text, old), old, new)
  }
}

fn apply_match(parts, old, new) {
  case parts {
    Error(Nil) -> Error(MissingText)
    Ok(#(before, after)) -> apply_unique(before, after, old, new)
  }
}

fn apply_unique(before, after, old, new) {
  // Include overlapping matches in the ambiguity check.
  let rest = old |> to_utf_codepoints |> drop(1) |> from_utf_codepoints
  case contains(rest <> after, old) {
    True -> Error(AmbiguousText)
    False -> Ok(before <> new <> after)
  }
}

fn apply_insertion(text, placement, addition) {
  case placement {
    Beginning -> Ok(join_insertion(addition, [text]))
    AfterLine(index) -> apply_after(text, index, addition)
  }
}

fn apply_after(text, index, addition) {
  let lines = split(text, "\n")
  case index <= length(lines) {
    False -> Error(InvalidLine)
    True -> Ok(build_insertion(split_lines(lines, index), addition))
  }
}

fn build_insertion(parts, addition) {
  let #(before, after) = parts
  join(before, "\n") <> "\n" <> join_insertion(addition, after)
}

fn join_insertion(addition, after) {
  case after, ends_with(addition, "\n") {
    [], _ -> addition
    _, True -> addition <> join(after, "\n")
    _, False -> addition <> "\n" <> join(after, "\n")
  }
}
