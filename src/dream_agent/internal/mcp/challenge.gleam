//// Parse HTTP authentication challenges without interpreting destinations.
//// Keep every field boundary and split on commas only outside quoted strings.

import dream_agent/failure.{
  type McpFailure, InvalidChallenge, RepeatedChallengeParameter,
}
import gleam/dict.{type Dict, has_key, insert, new}
import gleam/list.{all, drop_while, map, reverse, split_while, try_fold}
import gleam/result.{try}
import gleam/string.{
  from_utf_codepoints, lowercase, to_utf_codepoints, utf_codepoint_to_int,
}

type Character =
  #(Int, UtfCodepoint)

type Text =
  List(Character)

pub type Entry {
  Parameters(name: String, fields: Dict(String, String))
  Encoded(name: String, value: String)
}

pub fn parse_headers(headers: List(String)) -> Result(List(Entry), McpFailure) {
  use entries <- try(try_fold(headers, [], parse_header))
  Ok(reverse(entries))
}

fn parse_header(
  entries: List(Entry),
  header: String,
) -> Result(List(Entry), McpFailure) {
  let input = map(to_utf_codepoints(header), codepoint_to_character)
  parse_parts(input, [], entries)
}

fn codepoint_to_character(point: UtfCodepoint) -> Character {
  #(utf_codepoint_to_int(point), point)
}

fn characters_to_text(chars: Text) -> String {
  from_utf_codepoints(map(chars, get_point))
}

fn get_point(char: Character) -> UtfCodepoint {
  char.1
}

fn parse_parts(
  input: Text,
  part: Text,
  entries: List(Entry),
) -> Result(List(Entry), McpFailure) {
  case input {
    [] -> parse_part(reverse(drop_while(part, is_space)), entries)
    [#(44, _), ..rest] -> parse_next(rest, drop_while(part, is_space), entries)
    [#(34, _) as quote, ..rest] -> validate_quote(rest, quote, part, entries)
    [char, ..rest] -> parse_parts(rest, [char, ..part], entries)
  }
}

fn parse_next(
  rest: Text,
  part: Text,
  entries: List(Entry),
) -> Result(List(Entry), McpFailure) {
  use next <- try(parse_part(reverse(part), entries))
  parse_parts(rest, [], next)
}

fn validate_quote(
  rest: Text,
  quote: Character,
  prior: Text,
  entries: List(Entry),
) -> Result(List(Entry), McpFailure) {
  case drop_while(prior, is_space) {
    [#(61, _), ..] -> parse_quoted(rest, [quote, ..prior], entries)
    _ -> Error(InvalidChallenge)
  }
}

fn handle_quote_end(
  rest: Text,
  part: Text,
  entries: List(Entry),
) -> Result(List(Entry), McpFailure) {
  case rest {
    [] -> parse_part(reverse(part), entries)
    [#(44, _), ..tail] -> parse_next(tail, part, entries)
    _ -> Error(InvalidChallenge)
  }
}

fn parse_quoted(
  input: Text,
  part: Text,
  entries: List(Entry),
) -> Result(List(Entry), McpFailure) {
  case input {
    [] -> Error(InvalidChallenge)
    [#(34, _), ..rest] ->
      handle_quote_end(drop_while(rest, is_space), part, entries)
    [#(92, _), char, ..rest] -> add_quoted(char, rest, part, entries)
    [char, ..rest] -> add_quoted(char, rest, part, entries)
  }
}

fn add_quoted(
  char: Character,
  rest: Text,
  part: Text,
  entries: List(Entry),
) -> Result(List(Entry), McpFailure) {
  case char.0 {
    9 -> parse_quoted(rest, [char, ..part], entries)
    code if code < 32 || code == 127 -> Error(InvalidChallenge)
    _ -> parse_quoted(rest, [char, ..part], entries)
  }
}

fn is_space(char: Character) -> Bool {
  char.0 == 32 || char.0 == 9
}

fn is_token(char: Character) -> Bool {
  case char.0 {
    code if code >= 48 && code <= 57 -> True
    code if code >= 65 && code <= 90 -> True
    code if code >= 97 && code <= 122 -> True
    33
    | 35
    | 36
    | 37
    | 38
    | 39
    | 42
    | 43
    | 45
    | 46
    | 94
    | 95
    | 96
    | 124
    | 126 -> True
    _ -> False
  }
}

fn is_encoded(char: Character) -> Bool {
  case char.0 {
    43 | 45 | 46 | 47 | 95 | 126 -> True
    code if code >= 48 && code <= 57 -> True
    code if code >= 65 && code <= 90 -> True
    code if code >= 97 && code <= 122 -> True
    _ -> False
  }
}

fn is_padding(char: Character) -> Bool {
  char.0 == 61
}

fn is_token68(chars: Text) -> Bool {
  let #(body, padding) = split_while(chars, is_encoded)
  body != [] && all(padding, is_padding)
}

fn parse_part(
  part: Text,
  entries: List(Entry),
) -> Result(List(Entry), McpFailure) {
  let chars = drop_while(part, is_space)
  let #(name, rest) = split_while(chars, is_token)
  parse_name(name, rest, entries)
}

fn parse_name(
  name: Text,
  rest: Text,
  entries: List(Entry),
) -> Result(List(Entry), McpFailure) {
  case name, rest {
    [], [] -> Ok(entries)
    [], _ -> Error(InvalidChallenge)
    _, _ -> parse_suffix(lowercase(characters_to_text(name)), rest, entries)
  }
}

fn parse_suffix(
  name: String,
  rest: Text,
  entries: List(Entry),
) -> Result(List(Entry), McpFailure) {
  case drop_while(rest, is_space) {
    [#(61, _), ..value] ->
      add_parameter(name, drop_while(value, is_space), entries)
    _ -> parse_scheme(name, rest, entries)
  }
}

fn parse_scheme(
  name: String,
  rest: Text,
  entries: List(Entry),
) -> Result(List(Entry), McpFailure) {
  case rest {
    [] -> Ok([Parameters(name, new()), ..entries])
    [#(32, _), ..body] -> parse_body(name, drop_while(body, is_space), entries)
    _ -> Error(InvalidChallenge)
  }
}

fn parse_body(
  name: String,
  body: Text,
  entries: List(Entry),
) -> Result(List(Entry), McpFailure) {
  case is_token68(body) {
    True -> Ok([Encoded(name, characters_to_text(body)), ..entries])
    False -> parse_first(body, [Parameters(name, new()), ..entries])
  }
}

fn parse_first(
  body: Text,
  entries: List(Entry),
) -> Result(List(Entry), McpFailure) {
  let #(key, rest) = split_while(body, is_token)
  case key, drop_while(rest, is_space) {
    [_, ..], [#(61, _), ..value] ->
      add_parameter(
        lowercase(characters_to_text(key)),
        drop_while(value, is_space),
        entries,
      )
    _, _ -> Error(InvalidChallenge)
  }
}

fn add_parameter(
  key: String,
  value: Text,
  entries: List(Entry),
) -> Result(List(Entry), McpFailure) {
  case entries {
    [Parameters(name, fields), ..rest] ->
      add_value(key, value, name, fields, rest)
    _ -> Error(InvalidChallenge)
  }
}

fn add_value(
  key: String,
  value: Text,
  name: String,
  fields: Dict(String, String),
  rest: List(Entry),
) -> Result(List(Entry), McpFailure) {
  use decoded <- try(parse_value(value))
  case has_key(fields, key) {
    True -> Error(RepeatedChallengeParameter)
    False -> Ok([Parameters(name, insert(fields, key, decoded)), ..rest])
  }
}

fn parse_value(value: Text) -> Result(String, McpFailure) {
  case value {
    [] -> Error(InvalidChallenge)
    [#(34, _), ..body] -> Ok(characters_to_text(body))
    _ -> parse_token(value)
  }
}

fn parse_token(value: Text) -> Result(String, McpFailure) {
  case all(value, is_token) {
    True -> Ok(characters_to_text(value))
    False -> Error(InvalidChallenge)
  }
}
