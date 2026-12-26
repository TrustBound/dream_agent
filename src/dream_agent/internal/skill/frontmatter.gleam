//// Decode the documented mapping subset without resolving aliases or tags.

import dream_agent/failure.{
  type ConfigFault, DuplicateSkillField, InvalidSkillHeader, MissingFrontmatter,
  UnclosedFrontmatter,
}
import gleam/dict.{type Dict, has_key, insert, new, to_list}
import gleam/dynamic.{type Dynamic, bool, nil, properties, string}
import gleam/dynamic/decode
import gleam/json.{parse}
import gleam/list.{drop_while, map, reverse, split_while, try_map}
import gleam/result.{replace_error, try, unwrap}
import gleam/string.{
  concat, contains, ends_with, join, pop_grapheme, replace, split, split_once,
  starts_with, trim, trim_end, trim_start,
}

type Fields =
  Dict(String, Dynamic)

type Lines =
  List(String)

pub fn parse_document(text: String) -> Result(#(String, String), ConfigFault) {
  let #(line, rest) = get_line(trim_marker(text))
  case trim_end(line) == "---" {
    True -> parse_header(rest, [])
    False -> Error(MissingFrontmatter)
  }
}

pub fn parse_fields(text: String) -> Result(Fields, ConfigFault) {
  let normalized = replace(text, "\r\n", "\n")
  use Nil <- try(require_valid(!contains(normalized, "\r")))
  let lines = split(normalized, "\n") |> reverse |> omit_terminal |> reverse
  parse_mapping(lines, new(), True)
}

fn omit_terminal(lines) {
  case lines {
    ["", ..rest] -> rest
    _ -> lines
  }
}

fn require_valid(valid) {
  case valid {
    True -> Ok(Nil)
    False -> Error(InvalidSkillHeader)
  }
}

fn is_comment(line: String) -> Bool {
  let text = trim_start(line)
  text == "" || starts_with(text, "#")
}

fn parse_mapping(
  lines: Lines,
  fields: Fields,
  root: Bool,
) -> Result(Fields, ConfigFault) {
  case drop_while(lines, is_comment) {
    [] -> Ok(fields)
    [line, ..rest] -> parse_field(line, rest, fields, root)
  }
}

fn parse_field(line, rest, fields, root) {
  use Nil <- try(require_valid(line == trim_start(line)))
  use pair <- try(split_once(line, ":") |> replace_error(InvalidSkillHeader))
  let #(raw, tail) = pair
  use Nil <- try(require_valid(is_separated(tail)))
  use Nil <- try(require_valid(trim_comment(raw) == trim_end(raw)))
  use key <- try(parse_text(trim_end(raw)))
  use Nil <- try(require_unique(fields, key))
  use value <- try(parse_value(key, trim(tail), rest, root))
  let #(item, remaining) = value
  parse_mapping(remaining, insert(fields, key, item), root)
}

fn require_unique(fields, key) {
  case has_key(fields, key) {
    True -> Error(DuplicateSkillField)
    False -> require_valid(key != "" && key != "<<")
  }
}

fn parse_value(key, text, lines, root) {
  case key, text, root {
    "metadata", _, True -> parse_plain(key, trim_comment(text), lines, root)
    _, "|" <> _, _ | _, ">" <> _, _ -> parse_block(trim_comment(text), lines)
    _, "'" <> _, _ | _, "\"" <> _, _ -> parse_scalar(text, lines)
    _, _, _ -> parse_plain(key, trim_comment(text), lines, root)
  }
}

fn trim_comment(text) {
  text |> replace("\t#", " #") |> split(" #") |> get_first |> trim_end
}

fn get_first(parts) {
  case parts {
    [first, ..] -> first
    [] -> ""
  }
}

fn parse_plain(key, text, lines, root) {
  case key, text, root {
    "metadata", "", True | "metadata", "#" <> _, True -> parse_metadata(lines)
    "metadata", "{}", True -> Ok(#(properties([]), lines))
    "metadata", _, True -> Error(InvalidSkillHeader)
    _, "", _ | _, "#" <> _, _ -> Ok(#(nil(), lines))
    _, _, _ -> parse_scalar(text, lines)
  }
}

fn parse_metadata(lines) {
  let #(nested, rest) = split_while(lines, is_indented)
  use rows <- try(remove_indent(drop_while(nested, is_comment)))
  use Nil <- try(require_valid(rows != []))
  use metadata <- try(parse_mapping(rows, new(), False))
  Ok(#(properties(map(to_list(metadata), field_to_pair)), rest))
}

fn field_to_pair(field: #(String, Dynamic)) {
  #(string(field.0), field.1)
}

fn is_indented(line: String) -> Bool {
  line == "" || starts_with(line, " ")
}

fn remove_indent(rows) {
  let first = get_first(drop_while(rows, is_blank))
  let spaces = concat(get_spaces(first, []))
  try_map(rows, remove_prefix(_, spaces))
}

fn is_blank(line: String) -> Bool {
  trim(line) == ""
}

fn get_spaces(line, parts) {
  case line {
    " " <> tail -> get_spaces(tail, [" ", ..parts])
    _ -> parts
  }
}

fn remove_prefix(line, spaces) {
  case is_blank(line) {
    True -> Ok("")
    False -> remove_spaces(line, spaces)
  }
}

fn remove_spaces(line, spaces) {
  use Nil <- try(require_valid(spaces != "" && starts_with(line, spaces)))
  use parts <- try(
    split_once(line, spaces) |> replace_error(InvalidSkillHeader),
  )
  Ok(parts.1)
}

fn parse_scalar(text, lines) {
  use item <- try(parse_item(text))
  Ok(#(item, lines))
}

fn parse_item(text) {
  case text {
    "true" | "True" | "TRUE" -> Ok(bool(True))
    "false" | "False" | "FALSE" -> Ok(bool(False))
    "~" | "null" | "Null" | "NULL" -> Ok(nil())
    "'" <> _ | "\"" <> _ -> parse_string(text)
    _ -> parse_number_or_text(text)
  }
}

fn parse_number_or_text(text) {
  use plain <- try(validate_plain(text))
  // A plain scalar can be ordinary text even when it is not a JSON number.
  Ok(unwrap(parse(plain, decode.dynamic), string(plain)))
}

fn is_separated(tail: String) -> Bool {
  case tail {
    "" | " " <> _ | "\t" <> _ -> True
    _ -> False
  }
}

fn is_comment_tail(rest: String) -> Bool {
  case rest {
    "" -> True
    _ -> has_comment(rest)
  }
}

fn has_comment(rest: String) -> Bool {
  is_separated(rest) && starts_with(trim_start(rest), "#")
}

fn has_mapping_separator(text: String) -> Bool {
  contains(text, ": ") || contains(text, ":\t")
}

fn parse_string(text) {
  use value <- try(parse_text(text))
  Ok(string(value))
}

fn parse_text(text) {
  case text {
    "'" <> rest -> parse_single(rest, [])
    "\"" <> rest -> parse_double(rest, ["\""])
    _ -> validate_plain(text)
  }
}

fn parse_single(text, parts) {
  case text {
    "''" <> rest -> parse_single(rest, ["'", ..parts])
    "'" <> rest -> get_quoted(rest, parts)
    "" -> Error(InvalidSkillHeader)
    _ -> parse_character(text, parts, parse_single)
  }
}

fn parse_double(text, parts) {
  case text {
    "\\\"" <> rest -> parse_double(rest, ["\\\"", ..parts])
    "\\\\" <> rest -> parse_double(rest, ["\\\\", ..parts])
    "\"" <> rest -> parse_json_string(rest, ["\"", ..parts])
    "" -> Error(InvalidSkillHeader)
    _ -> parse_character(text, parts, parse_double)
  }
}

fn parse_json_string(rest, parts) {
  use quoted <- try(get_quoted(rest, parts))
  parse(quoted, decode.string) |> replace_error(InvalidSkillHeader)
}

fn get_quoted(rest, parts) {
  use Nil <- try(require_valid(is_comment_tail(rest)))
  Ok(concat(reverse(parts)))
}

fn validate_plain(text) {
  case text {
    ""
    | "[" <> _
    | "{" <> _
    | "!" <> _
    | "*" <> _
    | "&" <> _
    | "%" <> _
    | "@" <> _
    | "]" <> _
    | "}" <> _
    | "," <> _
    | "- " <> _
    | "? " <> _
    | "#" <> _ -> Error(InvalidSkillHeader)
    _ -> validate_colon(text)
  }
}

fn validate_colon(text) {
  use Nil <- try(require_valid(
    !has_mapping_separator(text) && !ends_with(text, ":"),
  ))
  Ok(text)
}

fn parse_character(text, parts, next) {
  use pair <- try(pop_grapheme(text) |> replace_error(InvalidSkillHeader))
  next(pair.1, [pair.0, ..parts])
}

fn parse_block(style, lines) {
  use Nil <- try(validate_style(style))
  let #(nested, rest) = split_while(lines, is_indented)
  use rows <- try(remove_indent(nested))
  let content = build_lines(rows, starts_with(style, ">"), False, [])
  Ok(#(string(trim_block(style, content)), rest))
}

fn validate_style(style) {
  case style {
    "|" | "|+" | "|-" | ">" | ">-" | ">+" -> Ok(Nil)
    _ -> Error(InvalidSkillHeader)
  }
}

fn build_lines(rows, fold, previous, parts) {
  case rows {
    [] -> concat(reverse(parts))
    [line, ..tail] -> add_line(line, tail, fold, previous, parts)
  }
}

fn add_line(line, tail, fold, previous, parts) {
  let ordinary = !is_indented(line) && !starts_with(line, "\t")
  let next = get_first(tail)
  let sep = get_separator(fold, ordinary, previous, line, next)
  build_lines(tail, fold, ordinary, [sep, line, ..parts])
}

fn get_separator(fold, ordinary, previous, line, next) {
  case fold, ordinary, previous, line, next {
    False, _, _, _, _
    | _, _, _, _, ""
    | _, _, _, _, " " <> _
    | _, _, _, _, "\t" <> _
    -> "\n"
    True, True, _, _, _ -> " "
    True, False, True, "", _ -> ""
    _, _, _, _, _ -> "\n"
  }
}

fn trim_block(style, content) {
  case style {
    "|+" | ">+" -> content
    "|-" | ">-" -> trim_breaks(content)
    _ -> get_clipped(trim_breaks(content))
  }
}

fn trim_breaks(content) {
  content
  |> split("\n")
  |> reverse
  |> drop_while(is_empty_line)
  |> reverse
  |> join("\n")
}

fn is_empty_line(line: String) -> Bool {
  line == ""
}

fn get_clipped(content) {
  case content {
    "" -> ""
    _ -> content <> "\n"
  }
}

fn get_line(text: String) -> #(String, String) {
  case split_once(text, "\n") {
    Ok(#(line, rest)) -> #(line <> "\n", rest)
    Error(Nil) -> #(text, "")
  }
}

fn parse_header(
  remaining: String,
  lines: List(String),
) -> Result(#(String, String), ConfigFault) {
  let #(line, rest) = get_line(remaining)
  case trim_end(line) == "---" {
    True -> Ok(#(concat(reverse(lines)), rest))
    False -> parse_next_line(line, rest, lines)
  }
}

fn parse_next_line(
  line: String,
  rest: String,
  lines: List(String),
) -> Result(#(String, String), ConfigFault) {
  case rest {
    "" -> Error(UnclosedFrontmatter)
    _ -> parse_header(rest, [line, ..lines])
  }
}

fn trim_marker(source) {
  case source {
    "\u{FEFF}" <> rest -> rest
    _ -> source
  }
}
