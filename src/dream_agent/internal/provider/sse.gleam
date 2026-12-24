//// Incremental HTTP event framing. Decode UTF-8 only after assembling a line.
//// Keep fragments in reverse order so a long split line is never rescanned.

import dream_agent/failure.{
  type ProviderFailure, ResponseUnreadable, StreamBroken,
}
import gleam/bit_array.{concat, to_string}
import gleam/list.{reverse}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}
import gleam/string.{contains, join, split_once}

pub opaque type Reader {
  Reader(
    first: Bool,
    after_return: Bool,
    fragments: List(BitArray),
    name: String,
    id: String,
    data: List(String),
  )
}

pub type Frame {
  Frame(name: String, id: String, data: String)
}

pub fn create_reader() -> Reader {
  Reader(True, False, [], "", "", [])
}

pub fn parse_chunk(
  reader: Reader,
  bytes: BitArray,
) -> Result(#(Reader, List(Frame)), ProviderFailure) {
  walk_frames(bytes, reader, [])
}

// Stop on the first frame so that a terminal reply and a later transport
// failure have the same outcome for every possible chunk boundary.
pub fn parse_frame(
  reader: Reader,
  bytes: BitArray,
) -> Result(#(Reader, Option(#(Frame, BitArray))), ProviderFailure) {
  case reader.after_return, bytes {
    _, <<>> -> Ok(#(reader, None))
    True, <<10, rest:bits>> ->
      parse_frame(Reader(..reader, after_return: False), rest)
    _, _ -> walk_line(bytes, <<>>, reader)
  }
}

pub fn validate_end(reader: Reader) -> Result(Nil, ProviderFailure) {
  case reader.fragments, reader.data, reader.name {
    [], [], "" -> Ok(Nil)
    _, _, _ -> Error(StreamBroken("Unfinished server event"))
  }
}

fn walk_frames(
  bytes: BitArray,
  reader: Reader,
  events: List(Frame),
) -> Result(#(Reader, List(Frame)), ProviderFailure) {
  use #(next, frame) <- try(parse_frame(reader, bytes))
  case frame {
    None -> Ok(#(next, reverse(events)))
    Some(#(event, rest)) -> walk_frames(rest, next, [event, ..events])
  }
}

fn walk_line(
  bytes: BitArray,
  prefix: BitArray,
  reader: Reader,
) -> Result(#(Reader, Option(#(Frame, BitArray))), ProviderFailure) {
  case bytes {
    <<>> ->
      Ok(#(
        Reader(..reader, after_return: False, fragments: [
          prefix,
          ..reader.fragments
        ]),
        None,
      ))
    <<10, rest:bits>> ->
      apply_line(prefix, rest, Reader(..reader, after_return: False))
    <<13, rest:bits>> ->
      apply_line(prefix, rest, Reader(..reader, after_return: True))
    <<byte, rest:bits>> -> walk_line(rest, <<prefix:bits, byte>>, reader)
    _ -> Error(ResponseUnreadable("Expected a byte stream"))
  }
}

fn apply_line(
  prefix: BitArray,
  rest: BitArray,
  reader: Reader,
) -> Result(#(Reader, Option(#(Frame, BitArray))), ProviderFailure) {
  let bytes = concat(reverse([prefix, ..reader.fragments]))
  use line <- try(parse_line(bytes))
  let ready = Reader(..reader, first: False, fragments: [])
  let #(next, event) = apply_field(trim_marker(line, reader.first), ready)
  case event {
    None -> parse_frame(next, rest)
    Some(frame) -> Ok(#(next, Some(#(frame, rest))))
  }
}

fn parse_line(bytes: BitArray) -> Result(String, ProviderFailure) {
  case to_string(bytes) {
    Ok(text) -> Ok(text)
    Error(Nil) -> Error(ResponseUnreadable("Invalid UTF-8 in server event"))
  }
}

fn trim_marker(text: String, first: Bool) -> String {
  case first, text {
    True, "\u{feff}" <> body -> body
    _, _ -> text
  }
}

fn apply_field(line: String, reader: Reader) -> #(Reader, Option(Frame)) {
  case line {
    "" -> apply_boundary(reader)
    ":" <> _ -> #(reader, None)
    _ -> #(apply_pair(reader, split_field(line)), None)
  }
}

fn split_field(line: String) -> #(String, String) {
  case split_once(line, ":") {
    Ok(#(name, " " <> value)) -> #(name, value)
    Ok(pair) -> pair
    Error(Nil) -> #(line, "")
  }
}

fn apply_pair(reader: Reader, pair: #(String, String)) -> Reader {
  case pair {
    #("data", text) -> Reader(..reader, data: [text, ..reader.data])
    #("event", name) -> Reader(..reader, name: name)
    #("id", id) -> set_identifier(reader, id)
    // Reconnection hints are not model events. This reader owns no timer.
    _ -> reader
  }
}

fn set_identifier(reader: Reader, id: String) -> Reader {
  case contains(id, "\u{0000}") {
    True -> reader
    False -> Reader(..reader, id: id)
  }
}

fn apply_boundary(reader: Reader) -> #(Reader, Option(Frame)) {
  let next = Reader(..reader, data: [], name: "")
  case reader.data {
    [] -> #(next, None)
    lines -> #(
      next,
      Some(Frame(
        get_event_name(reader.name),
        reader.id,
        join(reverse(lines), "\n"),
      )),
    )
  }
}

fn get_event_name(name: String) -> String {
  case name {
    "" -> "message"
    other -> other
  }
}
