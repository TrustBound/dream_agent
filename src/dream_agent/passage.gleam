//// Split Markdown at application-selected line boundaries without discarding
//// text. The application can use an outline detector or any other strategy.

import dream_agent/history.{type Origin}
import gleam/bit_array.{byte_size, from_string}
import gleam/list.{reverse}
import gleam/string.{concat, split}

/// Preserve the source chain, including all upstream dependencies.
pub type Markdown {
  /// Keep original line endings and whitespace.
  Markdown(origin: Origin, text: String)
}

/// Locate a passage in the original UTF-8 payload.
pub type Passage {
  /// Offset is measured in bytes from the beginning of the source.
  Passage(origin: Origin, offset: Int, text: String)
}

type Cursor {
  Cursor(
    origin: Origin,
    offset: Int,
    lines: List(String),
    finished: List(Passage),
  )
}

/// Start a passage before each matching line. The predicate sees the line
/// without its newline. The returned passages retain every original byte.
///
/// ### Preserve source positions through ingestion <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/outline.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_access.{type AgentRef}
/// import dream_agent/agent.{type Agent, agent}
/// import dream_agent/application.{apply, create_application}
/// import dream_agent/config.{type Definition}
/// import dream_agent/memory_stage.{type Line, add_memory_stage}
/// import dream_agent/passage.{type Markdown, type Passage, split_markdown}
/// import gleam/list.{map}
/// import gleam/option.{type Option, map as map_option}
/// import gleam/string.{join, starts_with}
///
/// pub fn by_title(document: Markdown) -> List(Passage) {
///   split_markdown(document, before: title)
/// }
///
/// pub fn outline(
///   definition: Definition(Markdown, List(Passage)),
///   reference: AgentRef,
///   save: Line(services, List(Passage), List(Passage)),
/// ) -> Option(Agent(services, Markdown, List(Passage))) {
///   use operation <- map_option(create_application(
///     by_title,
///     definition:,
///     describe: preview,
///   ))
///   agent(name: "outline")
///   |> apply(with: operation, reference:)
///   |> add_memory_stage(save)
/// }
///
/// fn title(line: String) -> Bool {
///   starts_with(line, "# ")
/// }
///
/// fn preview(passages: List(Passage)) -> String {
///   join(map(passages, body), "")
/// }
///
/// fn body(passage: Passage) -> String {
///   passage.text
/// }
/// ```
pub fn split_markdown(
  document: Markdown,
  before boundary: fn(String) -> Bool,
) -> List(Passage) {
  let initial = Cursor(document.origin, 0, [], [])
  let final = walk_lines(split(document.text, on: "\n"), initial, boundary)
  reverse(final.finished)
}

fn walk_lines(lines, cursor, boundary) {
  case lines {
    [] | [""] -> build_passage(cursor)
    [last] -> build_passage(add_line(cursor, last, boundary(last)))
    [line, ..rest] ->
      walk_lines(rest, add_line(cursor, line <> "\n", boundary(line)), boundary)
  }
}

fn add_line(cursor: Cursor, line, start) {
  let current = case start {
    True -> build_passage(cursor)
    False -> cursor
  }
  Cursor(..current, lines: [line, ..current.lines])
}

fn build_passage(cursor: Cursor) {
  case cursor.lines {
    [] -> cursor
    lines -> {
      let text = concat(reverse(lines))
      let value = Passage(cursor.origin, cursor.offset, text)
      Cursor(cursor.origin, cursor.offset + byte_size(from_string(text)), [], [
        value,
        ..cursor.finished
      ])
    }
  }
}
