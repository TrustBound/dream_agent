//// Read binary Bedrock frames before passing them to a model adapter.
//// All headers, bytes and failure details belong on the private side.

import dream_agent/failure.{
  type ProviderFailure, InvalidProviderData, ResponseUnreadable, StreamBroken,
  StreamRejected,
}
import dream_agent/internal/bedrock/frame.{
  type Reader, Complete, Waiting, create_reader, parse_frame, validate_end,
}
import dream_agent/provider.{type StreamStep, Reading, ResponseReady}
import gleam/bit_array.{base64_decode, to_string}
import gleam/dict.{type Dict, get, has_key, insert, new}
import gleam/dynamic/decode.{at, string}
import gleam/json.{parse}
import gleam/result.{map_error, try}

/// A typed Amazon EventStream header.
pub type Header {
  /// Boolean header.
  Flag(Bool)
  /// Signed byte.
  Byte(Int)
  /// Signed short.
  Short(Int)
  /// Signed integer.
  Integer(Int)
  /// Signed long.
  Long(Int)
  /// Binary value.
  Bytes(BitArray)
  /// Validated UTF-8.
  Text(String)
  /// Wire timestamp in milliseconds since the epoch.
  Milliseconds(Int)
  /// UUID in network byte order.
  Identifier(BitArray)
}

/// One complete, checksum-verified event. Use parse_model_chunk for an
/// InvokeModelWithResponseStream chunk or read a named Converse event directly.
pub type Event {
  /// Fields include the original pseudo-headers.
  Event(name: String, headers: Dict(String, Header), payload: BitArray)
}

/// A reader with the adapter's own progress and terminal result.
pub opaque type Stream(state, output) {
  /// Use one reader per transport response.
  Stream(
    reader: Reader,
    step: StreamStep(state, output),
    handle: fn(state, Event) ->
      Result(StreamStep(state, output), ProviderFailure),
  )
}

type Fields =
  Dict(String, Header)

type Value =
  Result(#(Header, BitArray), ProviderFailure)

type Next(state, output) =
  Result(Stream(state, output), ProviderFailure)

/// Start an empty frame reader with the adapter's terminal-event check.
///
/// ### Read a scripted Bedrock model stream <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bedrock_frames.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/bedrock_stream.{
///   type Event, apply_chunk, create_stream, get_stream_result, parse_model_chunk,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/provider.{type StreamStep, Reading, ResponseReady}
/// import gleam/list.{reverse, try_fold}
/// import gleam/result.{try}
///
/// pub fn bedrock_frames(
///   chunks: List(BitArray),
/// ) -> Result(List(BitArray), ProviderFailure) {
///   let stream = create_stream([], handle: handle_event)
///   use final <- try(try_fold(chunks, stream, apply_chunk))
///   get_stream_result(final)
/// }
///
/// // A scripted model uses a dedicated terminal payload. Real adapters
/// // must verify their own provider's terminal response.
/// fn handle_event(
///   parts: List(BitArray),
///   event: Event,
/// ) -> Result(StreamStep(List(BitArray), List(BitArray)), ProviderFailure) {
///   use payload <- try(parse_model_chunk(event))
///   case payload {
///     <<"done":utf8>> -> Ok(ResponseReady(reverse(parts)))
///     _ -> Ok(Reading([payload, ..parts]))
///   }
/// }
/// ```
pub fn create_stream(
  initial: state,
  handle handle: fn(state, Event) ->
    Result(StreamStep(state, output), ProviderFailure),
) -> Stream(state, output) {
  Stream(create_reader(), Reading(initial), handle)
}

/// Supply the next bytes in transport order. Stop on any error.
///
/// ### Read a scripted Bedrock model stream <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bedrock_frames.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/bedrock_stream.{
///   type Event, apply_chunk, create_stream, get_stream_result, parse_model_chunk,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/provider.{type StreamStep, Reading, ResponseReady}
/// import gleam/list.{reverse, try_fold}
/// import gleam/result.{try}
///
/// pub fn bedrock_frames(
///   chunks: List(BitArray),
/// ) -> Result(List(BitArray), ProviderFailure) {
///   let stream = create_stream([], handle: handle_event)
///   use final <- try(try_fold(chunks, stream, apply_chunk))
///   get_stream_result(final)
/// }
///
/// // A scripted model uses a dedicated terminal payload. Real adapters
/// // must verify their own provider's terminal response.
/// fn handle_event(
///   parts: List(BitArray),
///   event: Event,
/// ) -> Result(StreamStep(List(BitArray), List(BitArray)), ProviderFailure) {
///   use payload <- try(parse_model_chunk(event))
///   case payload {
///     <<"done":utf8>> -> Ok(ResponseReady(reverse(parts)))
///     _ -> Ok(Reading([payload, ..parts]))
///   }
/// }
/// ```
pub fn apply_chunk(
  stream: Stream(state, output),
  bytes: BitArray,
) -> Result(Stream(state, output), ProviderFailure) {
  use progress <- try(parse_frame(stream.reader, bytes))
  case progress {
    Waiting(reader) -> Ok(Stream(..stream, reader: reader))
    Complete(fields, payload, rest) ->
      handle_frame(stream, fields, payload, rest)
  }
}

/// Call at transport EOF. A partial frame or missing model terminal is a failure.
///
/// ### Read a scripted Bedrock model stream <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bedrock_frames.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/bedrock_stream.{
///   type Event, apply_chunk, create_stream, get_stream_result, parse_model_chunk,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/provider.{type StreamStep, Reading, ResponseReady}
/// import gleam/list.{reverse, try_fold}
/// import gleam/result.{try}
///
/// pub fn bedrock_frames(
///   chunks: List(BitArray),
/// ) -> Result(List(BitArray), ProviderFailure) {
///   let stream = create_stream([], handle: handle_event)
///   use final <- try(try_fold(chunks, stream, apply_chunk))
///   get_stream_result(final)
/// }
///
/// // A scripted model uses a dedicated terminal payload. Real adapters
/// // must verify their own provider's terminal response.
/// fn handle_event(
///   parts: List(BitArray),
///   event: Event,
/// ) -> Result(StreamStep(List(BitArray), List(BitArray)), ProviderFailure) {
///   use payload <- try(parse_model_chunk(event))
///   case payload {
///     <<"done":utf8>> -> Ok(ResponseReady(reverse(parts)))
///     _ -> Ok(Reading([payload, ..parts]))
///   }
/// }
/// ```
pub fn get_stream_result(
  stream: Stream(state, output),
) -> Result(output, ProviderFailure) {
  use Nil <- try(validate_end(stream.reader))
  case stream.step {
    Reading(_) -> Error(StreamBroken("Missing terminal event"))
    ResponseReady(output) -> Ok(output)
  }
}

/// Decode the JSON and Base64 envelope of a model chunk once.
///
/// ### Read a scripted Bedrock model stream <a href="https://github.com/TrustBound/dream_agent/blob/1.0.0/test/snippets/bedrock_frames.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_agent/bedrock_stream.{
///   type Event, apply_chunk, create_stream, get_stream_result, parse_model_chunk,
/// }
/// import dream_agent/failure.{type ProviderFailure}
/// import dream_agent/provider.{type StreamStep, Reading, ResponseReady}
/// import gleam/list.{reverse, try_fold}
/// import gleam/result.{try}
///
/// pub fn bedrock_frames(
///   chunks: List(BitArray),
/// ) -> Result(List(BitArray), ProviderFailure) {
///   let stream = create_stream([], handle: handle_event)
///   use final <- try(try_fold(chunks, stream, apply_chunk))
///   get_stream_result(final)
/// }
///
/// // A scripted model uses a dedicated terminal payload. Real adapters
/// // must verify their own provider's terminal response.
/// fn handle_event(
///   parts: List(BitArray),
///   event: Event,
/// ) -> Result(StreamStep(List(BitArray), List(BitArray)), ProviderFailure) {
///   use payload <- try(parse_model_chunk(event))
///   case payload {
///     <<"done":utf8>> -> Ok(ResponseReady(reverse(parts)))
///     _ -> Ok(Reading([payload, ..parts]))
///   }
/// }
/// ```
pub fn parse_model_chunk(event: Event) -> Result(BitArray, ProviderFailure) {
  case event.name {
    "chunk" -> parse_payload(event.payload)
    _ -> Error(ResponseUnreadable("Expected a Bedrock model chunk"))
  }
}

fn parse_payload(payload: BitArray) -> Result(BitArray, ProviderFailure) {
  use text <- try(parse_text(payload))
  use encoded <- try(
    parse(text, at(["bytes"], string)) |> map_error(InvalidProviderData),
  )
  case base64_decode(encoded) {
    Ok(data) -> Ok(data)
    Error(Nil) -> Error(ResponseUnreadable("Invalid model chunk encoding"))
  }
}

fn handle_frame(
  stream: Stream(state, output),
  fields: BitArray,
  payload: BitArray,
  rest: BitArray,
) -> Next(state, output) {
  use headers <- try(parse_headers(fields, new()))
  use kind <- try(require_text(headers, ":message-type"))
  use event <- try(build_event(kind, headers, payload))
  use next <- try(apply_event(stream, event))
  apply_chunk(Stream(..stream, reader: create_reader(), step: next), rest)
}

fn apply_event(
  stream: Stream(state, output),
  event: Event,
) -> Result(StreamStep(state, output), ProviderFailure) {
  case stream.step {
    Reading(state) -> stream.handle(state, event)
    ResponseReady(_) -> Error(ResponseUnreadable("Data after terminal event"))
  }
}

fn build_event(
  kind: String,
  headers: Fields,
  payload: BitArray,
) -> Result(Event, ProviderFailure) {
  case kind {
    "event" -> create_event(headers, payload)
    "exception" -> create_exception(headers, payload)
    "error" -> create_error(headers)
    _ -> Error(ResponseUnreadable("Unknown event message type"))
  }
}

fn create_event(
  headers: Fields,
  payload: BitArray,
) -> Result(Event, ProviderFailure) {
  use name <- try(require_text(headers, ":event-type"))
  Ok(Event(name, headers, payload))
}

fn create_exception(
  headers: Fields,
  payload: BitArray,
) -> Result(Event, ProviderFailure) {
  use code <- try(require_text(headers, ":exception-type"))
  use message <- try(parse_text(payload))
  Error(StreamRejected(code, message))
}

fn create_error(headers: Fields) -> Result(Event, ProviderFailure) {
  use code <- try(require_text(headers, ":error-code"))
  use message <- try(require_text(headers, ":error-message"))
  Error(StreamRejected(code, message))
}

fn require_text(
  headers: Fields,
  name: String,
) -> Result(String, ProviderFailure) {
  case get(headers, name) {
    Ok(Text(value)) if value != "" -> Ok(value)
    Error(Nil) | Ok(_) ->
      Error(ResponseUnreadable("Missing or invalid " <> name))
  }
}

fn parse_headers(
  bytes: BitArray,
  headers: Fields,
) -> Result(Fields, ProviderFailure) {
  case bytes {
    <<>> -> Ok(headers)
    <<size, name:bytes-size(size), kind, rest:bits>> if size > 0 ->
      add_header(headers, name, kind, rest)
    _ -> Error(ResponseUnreadable("Malformed event header"))
  }
}

fn add_header(
  headers: Fields,
  bytes: BitArray,
  kind: Int,
  rest: BitArray,
) -> Result(Fields, ProviderFailure) {
  use name <- try(parse_text(bytes))
  use Nil <- try(validate_name(headers, name))
  use #(value, tail) <- try(parse_value(kind, rest))
  parse_headers(tail, insert(headers, name, value))
}

fn validate_name(
  headers: Fields,
  name: String,
) -> Result(Nil, ProviderFailure) {
  case has_key(headers, name) {
    True -> Error(ResponseUnreadable("Duplicate event header"))
    False -> Ok(Nil)
  }
}

fn parse_value(kind: Int, bytes: BitArray) -> Value {
  case kind, bytes {
    0, _ -> Ok(#(Flag(True), bytes))
    1, _ -> Ok(#(Flag(False), bytes))
    2, <<value:8-signed, rest:bits>> -> Ok(#(Byte(value), rest))
    3, <<value:16-signed, rest:bits>> -> Ok(#(Short(value), rest))
    4, <<value:32-signed, rest:bits>> -> Ok(#(Integer(value), rest))
    5, <<value:64-signed, rest:bits>> -> Ok(#(Long(value), rest))
    6, <<size:16, value:bytes-size(size), rest:bits>> ->
      Ok(#(Bytes(value), rest))
    7, <<size:16, value:bytes-size(size), rest:bits>> ->
      parse_string(value, rest)
    8, <<value:64, rest:bits>> -> Ok(#(Milliseconds(value), rest))
    9, <<value:bytes-size(16), rest:bits>> -> Ok(#(Identifier(value), rest))
    _, _ -> Error(ResponseUnreadable("Invalid event header value"))
  }
}

fn parse_string(bytes: BitArray, rest: BitArray) -> Value {
  use value <- try(parse_text(bytes))
  Ok(#(Text(value), rest))
}

fn parse_text(bytes: BitArray) -> Result(String, ProviderFailure) {
  case to_string(bytes) {
    Ok(value) -> Ok(value)
    Error(Nil) -> Error(ResponseUnreadable("Invalid event UTF-8"))
  }
}
