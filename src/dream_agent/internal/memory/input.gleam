//// Decode the provider's memory commands before any store lookup.

import dream_agent/internal/memory/file.{
  type Change, type FilePath, AfterLine, Beginning, Create, Insert, Replace,
  parse_file_path,
}
import dream_agent/schema.{
  type Schema, add_optional_field, build_schema, enum_schema, field,
  integer_schema, list_schema, string_schema,
}
import dream_agent/store/file_types.{type Selection, FromLine, Lines, WholeFile}
import dream_agent/tool.{type ToolFailure, ToolFailure}
import gleam/option.{type Option, None, Some, unwrap}
import gleam/result.{map, replace_error, try}

type Operation {
  Show
  Add
  Substitute
  Append
  Remove
  Move
}

pub type Request {
  Inspect(path: Option(FilePath), lines: Selection)
  Write(path: FilePath, change: Change)
  Delete(path: FilePath)
  Rename(source: FilePath, destination: FilePath)
}

pub fn create_schema() -> Schema(Result(Request, ToolFailure)) {
  use operation <- field("command", get_operations(), "File memory operation")
  use path <- add_optional_field(
    "path",
    string_schema(),
    "Virtual path within /memories",
  )
  use range <- add_optional_field(
    "view_range",
    list_schema(integer_schema()),
    "First and last lines for a file view",
  )
  use text <- add_optional_field(
    "file_text",
    string_schema(),
    "Initial file contents",
  )
  use old <- add_optional_field(
    "old_str",
    string_schema(),
    "Exact unique match",
  )
  use new <- add_optional_field("new_str", string_schema(), "Replacement text")
  use index <- add_optional_field(
    "insert_line",
    integer_schema(),
    "Insert after this line",
  )
  use addition <- add_optional_field(
    "insert_text",
    string_schema(),
    "Text to insert",
  )
  use source <- add_optional_field(
    "old_path",
    string_schema(),
    "Existing path to rename",
  )
  use destination <- add_optional_field("new_path", string_schema(), "New path")
  build_schema(parse_request(
    operation,
    path,
    range,
    text,
    old,
    new,
    index,
    addition,
    source,
    destination,
  ))
}

fn get_operations() {
  enum_schema(#("view", Show), [
    #("create", Add),
    #("str_replace", Substitute),
    #("insert", Append),
    #("delete", Remove),
    #("rename", Move),
  ])
}

fn parse_request(
  operation,
  path,
  range,
  text,
  old,
  new,
  index,
  addition,
  source,
  destination,
) {
  case
    operation,
    path,
    range,
    text,
    old,
    new,
    index,
    addition,
    source,
    destination
  {
    Show, Some(key), lines, None, None, None, None, None, None, None ->
      parse_view(key, lines)
    Add, Some(key), None, Some(value), None, None, None, None, None, None ->
      map(parse_key(key), Write(_, Create(value)))
    Substitute,
      Some(key),
      None,
      None,
      Some(before),
      after,
      None,
      None,
      None,
      None
    -> map(parse_key(key), Write(_, Replace(before, unwrap(after, ""))))
    Append,
      Some(key),
      None,
      None,
      None,
      None,
      Some(line),
      Some(value),
      None,
      None
    -> apply_insertion(key, line, value)
    Remove, Some(key), None, None, None, None, None, None, None, None ->
      map(parse_key(key), Delete)
    Move, None, None, None, None, None, None, None, Some(a), Some(b) ->
      parse_rename(a, b)
    _, _, _, _, _, _, _, _, _, _ ->
      Error(ToolFailure("Invalid memory command fields"))
  }
}

fn parse_view(key, lines) {
  use selection <- try(parse_selection(lines))
  build_view(key, selection)
}

fn build_view(key, selection) {
  case key, selection {
    "/memories", WholeFile -> Ok(Inspect(None, selection))
    "/memories", _ -> Error(ToolFailure("A range requires a file"))
    _, _ -> map(parse_key(key), create_view(_, selection))
  }
}

fn parse_selection(lines) {
  case lines {
    None -> Ok(WholeFile)
    Some([first, -1]) if first > 0 -> Ok(FromLine(first))
    Some([first, last]) if first > 0 && last >= first -> Ok(Lines(first, last))
    _ -> Error(ToolFailure("Invalid memory line range"))
  }
}

fn create_view(path, lines) {
  Inspect(Some(path), lines)
}

fn apply_insertion(key, line, value) {
  case line {
    0 -> map(parse_key(key), Write(_, Insert(Beginning, value)))
    n if n > 0 -> map(parse_key(key), Write(_, Insert(AfterLine(n), value)))
    _ -> Error(ToolFailure("Invalid insertion position"))
  }
}

fn parse_rename(a, b) {
  use source <- try(parse_key(a))
  map(parse_key(b), Rename(source, _))
}

fn parse_key(path) {
  replace_error(parse_file_path(path), ToolFailure("Invalid memory path"))
}
