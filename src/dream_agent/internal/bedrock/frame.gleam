//// Collect only bytes actually received. Check the two length fields before
//// trusting them. Frame data accumulates in reverse without repeated copying.

import dream_agent/failure.{
  type ProviderFailure, ResponseUnreadable, StreamBroken,
}
import gleam/bit_array.{bit_size, byte_size, concat}
import gleam/list.{reverse}
import gleam/result.{try}

pub opaque type Reader {
  Prelude(partial: BitArray)
  Collecting(body: Body, needed: Int, fragments: List(BitArray))
}

type Body {
  Body(checksum: Int, headers: Int, payload: Int)
}

pub type Progress {
  Waiting(reader: Reader)
  Complete(headers: BitArray, payload: BitArray, rest: BitArray)
}

type Step =
  Result(Progress, ProviderFailure)

pub fn create_reader() -> Reader {
  Prelude(<<>>)
}

pub fn parse_frame(reader: Reader, chunk: BitArray) -> Step {
  case bit_size(chunk) % 8 {
    0 -> walk_bytes(reader, chunk)
    _ -> Error(ResponseUnreadable("Expected whole event-stream bytes"))
  }
}

pub fn validate_end(reader: Reader) -> Result(Nil, ProviderFailure) {
  case reader {
    Prelude(<<>>) -> Ok(Nil)
    _ -> Error(StreamBroken("Truncated Bedrock event frame"))
  }
}

fn walk_bytes(reader: Reader, bytes: BitArray) -> Step {
  case reader, bytes {
    _, <<>> -> Ok(Waiting(reader))
    Prelude(<<>>), _ -> parse_prelude(bytes)
    Prelude(partial), _ -> parse_prelude(<<partial:bits, bytes:bits>>)
    Collecting(body, needed, fragments), _ ->
      add_fragment(body, needed, fragments, bytes)
  }
}

fn parse_prelude(bytes: BitArray) -> Step {
  case bytes {
    <<total:32, headers:32, expected:32, rest:bits>> ->
      start_frame(total, headers, expected, rest)
    _ -> Ok(Waiting(Prelude(bytes)))
  }
}

fn start_frame(
  total: Int,
  headers: Int,
  expected: Int,
  rest: BitArray,
) -> Step {
  let prefix = <<total:32, headers:32>>
  use Nil <- try(validate_checksum(get_checksum(prefix), expected))
  // The frame contains a twelve-byte prelude and a final CRC32.
  let payload = total - 12 - headers - 4
  case payload < 0 {
    True -> Error(ResponseUnreadable("Inconsistent event frame lengths"))
    False ->
      parse_body(
        Body(apply_checksum(expected, <<expected:32>>), headers, payload),
        rest,
        <<>>,
      )
  }
}

fn add_fragment(
  body: Body,
  needed: Int,
  fragments: List(BitArray),
  bytes: BitArray,
) -> Step {
  case bytes {
    <<part:bytes-size(needed), rest:bits>> ->
      parse_body(body, concat(reverse([part, ..fragments])), rest)
    _ ->
      Ok(
        Waiting(
          Collecting(body, needed - byte_size(bytes), [bytes, ..fragments]),
        ),
      )
  }
}

fn parse_body(body: Body, bytes: BitArray, tail: BitArray) -> Step {
  let Body(checksum, headers, payload) = body
  case bytes {
    <<
      fields:bytes-size(headers),
      data:bytes-size(payload),
      expected:32,
      rest:bits,
    >> -> handle_frame(checksum, fields, data, expected, rest, tail)
    _ ->
      Ok(
        Waiting(
          Collecting(body, headers + payload + 4 - byte_size(bytes), [bytes]),
        ),
      )
  }
}

fn handle_frame(
  checksum: Int,
  fields: BitArray,
  data: BitArray,
  expected: Int,
  rest: BitArray,
  tail: BitArray,
) -> Step {
  let actual = apply_checksum(apply_checksum(checksum, fields), data)
  use Nil <- try(validate_checksum(actual, expected))
  Ok(Complete(fields, data, join_bytes(rest, tail)))
}

fn join_bytes(rest: BitArray, tail: BitArray) -> BitArray {
  case tail {
    <<>> -> rest
    _ -> <<rest:bits, tail:bits>>
  }
}

fn validate_checksum(
  actual: Int,
  expected: Int,
) -> Result(Nil, ProviderFailure) {
  case actual == expected {
    True -> Ok(Nil)
    False -> Error(ResponseUnreadable("Invalid event frame checksum"))
  }
}

@external(erlang, "erlang", "crc32")
fn get_checksum(bytes: BitArray) -> Int

@external(erlang, "erlang", "crc32")
fn apply_checksum(previous: Int, bytes: BitArray) -> Int
