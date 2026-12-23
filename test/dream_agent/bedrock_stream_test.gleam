//// Reference frames encoded independently with Python struct and zlib CRC32.
//// Exercise whole frames, every split point and one-byte chunks through public APIs.

import dream_agent/bedrock_stream.{
  type Event, Byte, Bytes, Event, Flag, Identifier, Integer, Long, Milliseconds,
  Short, Text, apply_chunk, create_stream, get_stream_result,
}
import dream_agent/failure.{
  type ProviderFailure, InvalidProviderData, ResponseUnreadable, StreamBroken,
  StreamRejected,
}
import dream_agent/provider.{ResponseReady}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/bit_array.{base64_decode, byte_size}
import gleam/dict.{from_list}
import gleam/json.{UnexpectedEndOfInput}
import gleam/list.{repeat, reverse}
import gleam/result.{try}
import snippets/bedrock_frames.{bedrock_frames}

pub fn tests() -> TestSuite {
  describe("Bedrock binary streams", [
    it("preserve model bytes and order in one delivery", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAbwAAAEufTqftDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6IlptbHljM1E9In0prUecAAAAawAAAEtqzgEtDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6Ii93QUIifV42RroAAABvAAAAS59Op+0NOm1lc3NhZ2UtdHlwZQcABWV2ZW50CzpldmVudC10eXBlBwAFY2h1bmsNOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImJ5dGVzIjoiWkc5dVpRPT0ifVVj4oQ=",
        )

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Ok([<<"first":utf8>>, <<255, 0, 1>>]))
      |> or_fail_with(
        "Expected the operation to preserve model bytes and order in one delivery",
      )
    }),
    it("produce the same bytes at every possible split", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAbwAAAEufTqftDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6IlptbHljM1E9In0prUecAAAAawAAAEtqzgEtDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6Ii93QUIifV42RroAAABvAAAAS59Op+0NOm1lc3NhZ2UtdHlwZQcABWV2ZW50CzpldmVudC10eXBlBwAFY2h1bmsNOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImJ5dGVzIjoiWkc5dVpRPT0ifVVj4oQ=",
        )

      // Act
      let actual = splits(<<>>, data, [])

      // Assert
      actual
      |> should
      |> be_equal(repeat(
        Ok([<<"first":utf8>>, <<255, 0, 1>>]),
        byte_size(data) + 1,
      ))
      |> or_fail_with(
        "Expected the operation to produce the same bytes at every possible split",
      )
    }),
    it("read the stream one byte at a time", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAbwAAAEufTqftDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6IlptbHljM1E9In0prUecAAAAawAAAEtqzgEtDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6Ii93QUIifV42RroAAABvAAAAS59Op+0NOm1lc3NhZ2UtdHlwZQcABWV2ZW50CzpldmVudC10eXBlBwAFY2h1bmsNOmNvbnRlbnQtdHlwZQcAEGFwcGxpY2F0aW9uL2pzb257ImJ5dGVzIjoiWkc5dVpRPT0ifVVj4oQ=",
        )

      // Act
      let actual = bedrock_frames(fragments(data, []))

      // Assert
      actual
      |> should
      |> be_equal(Ok([<<"first":utf8>>, <<255, 0, 1>>]))
      |> or_fail_with(
        "Expected the operation to read the stream one byte at a time",
      )
    }),
    it("reject a partial prelude", fn() {
      // Arrange
      let data = fixture("AAAAbwAAAA==")

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamBroken("Truncated Bedrock event frame")))
      |> or_fail_with("Expected the operation to reject a partial prelude")
    }),
    it("reject EOF immediately after the prelude", fn() {
      // Arrange
      let data = fixture("AAAAbwAAAEufTqft")

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamBroken("Truncated Bedrock event frame")))
      |> or_fail_with(
        "Expected the operation to reject EOF immediately after the prelude",
      )
    }),
    it("reject a partial message checksum", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAbwAAAEufTqftDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6IlptbHljM1E9In0prUc=",
        )

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamBroken("Truncated Bedrock event frame")))
      |> or_fail_with(
        "Expected the operation to reject a partial message checksum",
      )
    }),
    it("reject a partial tail after a terminal message", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAbwAAAEufTqftDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6IlpHOXVaUT09In1VY+KEAAA=",
        )

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamBroken("Truncated Bedrock event frame")))
      |> or_fail_with(
        "Expected the operation to reject a partial tail after a terminal message",
      )
    }),
    it("wait only for received fragments of a declared body", fn() {
      // Arrange
      let data = fixture("/////wAAAAD/////YWJj")

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamBroken("Truncated Bedrock event frame")))
      |> or_fail_with(
        "Expected the operation to wait only for received fragments of a declared body",
      )
    }),
    it("require the model terminal even after a complete frame", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAbwAAAEufTqftDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6IlptbHljM1E9In0prUec",
        )

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamBroken("Missing terminal event")))
      |> or_fail_with(
        "Expected the operation to require the model terminal even after a complete frame",
      )
    }),
    it("refuse an empty reply", fn() {
      // Arrange
      let data = fixture("")

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamBroken("Missing terminal event")))
      |> or_fail_with("Expected the operation to refuse an empty reply")
    }),
    it("refuse another event after a terminal payload", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAbwAAAEufTqftDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6IlpHOXVaUT09In1VY+KEAAAAawAAAEtqzgEtDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6Ii93QUIifV42Rro=",
        )

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Data after terminal event")))
      |> or_fail_with(
        "Expected the operation to refuse another event after a terminal payload",
      )
    }),
    it("verify the prelude before trusting its lengths", fn() {
      // Arrange
      let data = fixture("AQAAbwAAAEufTqft")

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Invalid event frame checksum")))
      |> or_fail_with(
        "Expected the operation to verify the prelude before trusting its lengths",
      )
    }),
    it("reject a message checksum mismatch", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAbwAAAEufTqftDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6IlptbHljM1E9In0prUed",
        )

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Invalid event frame checksum")))
      |> or_fail_with(
        "Expected the operation to reject a message checksum mismatch",
      )
    }),
    it("reject a header block extending past the payload", fn() {
      // Arrange
      let data = fixture("AAAAFAAAAAj+mWYZ")

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Inconsistent event frame lengths")))
      |> or_fail_with(
        "Expected the operation to reject a header block extending past the payload",
      )
    }),
    it("reject an impossible frame length", fn() {
      // Arrange
      let data = fixture("AAAAAAAAAABlIt9p")

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Inconsistent event frame lengths")))
      |> or_fail_with(
        "Expected the operation to reject an impossible frame length",
      )
    }),
    it("reject an empty field name", fn() {
      // Arrange
      let data = fixture("AAAAGQAAAAlxDpI+AAcABXZhbHVlwb3FvA==")

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Malformed event header")))
      |> or_fail_with("Expected the operation to reject an empty field name")
    }),
    it("reject a truncated name", fn() {
      // Arrange
      let data = fixture("AAAAFAAAAAT3LyoyCGtlecQBFdE=")

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Malformed event header")))
      |> or_fail_with("Expected the operation to reject a truncated name")
    }),
    it("reject invalid UTF-8 in a field name", fn() {
      // Arrange
      let data = fixture("AAAAGgAAAAqvp7lUAf8HAAV2YWx1ZdFlOts=")

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Invalid event UTF-8")))
      |> or_fail_with(
        "Expected the operation to reject invalid UTF-8 in a field name",
      )
    }),
    it("reject invalid UTF-8 in a text value", fn() {
      // Arrange
      let data = fixture("AAAAFgAAAAZj4Rh+AXgHAAH/RpJ7Xg==")

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Invalid event UTF-8")))
      |> or_fail_with(
        "Expected the operation to reject invalid UTF-8 in a text value",
      )
    }),
    it("reject duplicate pseudo headers", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAcQAAAGGbJUfYDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29uDTptZXNzYWdlLXR5cGUHAAVldmVudBV/Vd0=",
        )

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Duplicate event header")))
      |> or_fail_with(
        "Expected the operation to reject duplicate pseudo headers",
      )
    }),
    it("reject a field with an undefined type", fn() {
      // Arrange
      let data = fixture("AAAAEwAAAAPba2OBAXhjUMXmxg==")

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Invalid event header value")))
      |> or_fail_with(
        "Expected the operation to reject a field with an undefined type",
      )
    }),
    it("reject incomplete fixed width values", fn() {
      // Arrange
      let data = fixture("AAAAFgAAAAZj4Rh+AXgFYWJjEuf1yQ==")

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Invalid event header value")))
      |> or_fail_with(
        "Expected the operation to reject incomplete fixed width values",
      )
    }),
    it("require a message type", fn() {
      // Arrange
      let data = fixture("AAAAEAAAAAAFwkjrfZjI/w==")

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Missing or invalid :message-type")))
      |> or_fail_with("Expected the operation to require a message type")
    }),
    it("reject a nontext event type", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAMwAAACMhxGxNDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQCYAmi5",
        )

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Missing or invalid :event-type")))
      |> or_fail_with("Expected the operation to reject a nontext event type")
    }),
    it("reject a missing exception type", fn() {
      // Arrange
      let data =
        fixture("AAAAKgAAABoTMRG2DTptZXNzYWdlLXR5cGUHAAlleGNlcHRpb24k1qzt")

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(ResponseUnreadable("Missing or invalid :exception-type")),
      )
      |> or_fail_with(
        "Expected the operation to reject a missing exception type",
      )
    }),
    it("reject an unrecognized message type", fn() {
      // Arrange
      let data = fixture("AAAAJgAAABbfd7CcDTptZXNzYWdlLXR5cGUHAAVvdGhlcurx+IM=")

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Unknown event message type")))
      |> or_fail_with(
        "Expected the operation to reject an unrecognized message type",
      )
    }),
    it("keep non-chunk events out of model data", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAPwAAAC0DjKxLDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcACG1ldGFkYXRhe33y8Zu7",
        )

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Expected a Bedrock model chunk")))
      |> or_fail_with(
        "Expected the operation to keep non-chunk events out of model data",
      )
    }),
    it("reject corrupt Base64 in a chunk", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAagAAAEtXriidDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6IiEhISJ9z7jxGA==",
        )

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Invalid model chunk encoding")))
      |> or_fail_with(
        "Expected the operation to reject corrupt Base64 in a chunk",
      )
    }),
    it("retain a structured JSON failure", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAXAAAAEt5z2W7DTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ue829y7c=",
        )

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(InvalidProviderData(UnexpectedEndOfInput)))
      |> or_fail_with(
        "Expected the operation to retain a structured JSON failure",
      )
    }),
    it("preserve Bedrock throttling evidence for admission", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAVAAAAEDebffyDTptZXNzYWdlLXR5cGUHAAlleGNlcHRpb24POmV4Y2VwdGlvbi10eXBlBwATdGhyb3R0bGluZ0V4Y2VwdGlvbmJ1c3k8a9o8",
        )

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamRejected("throttlingException", "busy")))
      |> or_fail_with(
        "Expected the operation to preserve Bedrock throttling evidence for admission",
      )
    }),
    it("surface a provider exception after a partial reply", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAbwAAAEufTqftDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6IlptbHljM1E9In0prUecAAAAagAAAEYpH1QgDTptZXNzYWdlLXR5cGUHAAlleGNlcHRpb24POmV4Y2VwdGlvbi10eXBlBwAZbW9kZWxTdHJlYW1FcnJvckV4Y2VwdGlvbnsibWVzc2FnZSI6ImZhaWxlZCJ9dJtNTQ==",
        )

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(StreamRejected(
          "modelStreamErrorException",
          "{\"message\":\"failed\"}",
        )),
      )
      |> or_fail_with(
        "Expected the operation to surface a provider exception after a partial reply",
      )
    }),
    it("honor a provider exception after an apparent terminal", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAbwAAAEufTqftDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcABWNodW5rDTpjb250ZW50LXR5cGUHABBhcHBsaWNhdGlvbi9qc29ueyJieXRlcyI6IlpHOXVaUT09In1VY+KEAAAAagAAAEYpH1QgDTptZXNzYWdlLXR5cGUHAAlleGNlcHRpb24POmV4Y2VwdGlvbi10eXBlBwAZbW9kZWxTdHJlYW1FcnJvckV4Y2VwdGlvbnsibWVzc2FnZSI6ImZhaWxlZCJ9dJtNTQ==",
        )

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(StreamRejected(
          "modelStreamErrorException",
          "{\"message\":\"failed\"}",
        )),
      )
      |> or_fail_with(
        "Expected the operation to honor a provider exception after an apparent terminal",
      )
    }),
    it("preserve an unmodeled failure and its code", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAVAAAAETZADPrDTptZXNzYWdlLXR5cGUHAAVlcnJvcgs6ZXJyb3ItY29kZQcABkRlbmllZA46ZXJyb3ItbWVzc2FnZQcAB3ByaXZhdGWK0aWz",
        )

      // Act
      let actual = bedrock_frames([data])

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamRejected("Denied", "private")))
      |> or_fail_with(
        "Expected the operation to preserve an unmodeled failure and its code",
      )
    }),
    it("reject a partial byte", fn() {
      // Act
      let actual = bedrock_frames([<<1:1>>])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(ResponseUnreadable("Expected whole event-stream bytes")),
      )
      |> or_fail_with("Expected the operation to reject a partial byte")
    }),
    it("retain all typed fields on a named Converse event", fn() {
      // Arrange
      let data =
        fixture(
          "AAAAsQAAAJ8oNXAYDTptZXNzYWdlLXR5cGUHAAVldmVudAs6ZXZlbnQtdHlwZQcACG1ldGFkYXRhAm9uAANvZmYBBHZhbDgC+QV2YWwxNgP/7AV2YWwzMgT///+6BXZhbDY0Bf////9NL6IABGRhdGEGAAIA/wV0aXRsZQcAAsOFBHRpbWUIAAABH3H7BMsKaWRlbnRpZmllcgkAAQIDBAUGBwgJCgsMDQ4Pe33RKdUy",
        )

      // Act
      let actual = read_event(data)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(
          Event(
            "metadata",
            from_list([
              #(":message-type", Text("event")),
              #(":event-type", Text("metadata")),
              #("on", Flag(True)),
              #("off", Flag(False)),
              #("val8", Byte(-7)),
              #("val16", Short(-20)),
              #("val32", Integer(-70)),
              #("val64", Long(-3_000_000_000)),
              #("data", Bytes(<<0, 255>>)),
              #("title", Text("Å")),
              #("time", Milliseconds(1_234_567_890_123)),
              #(
                "identifier",
                Identifier(<<
                  0,
                  1,
                  2,
                  3,
                  4,
                  5,
                  6,
                  7,
                  8,
                  9,
                  10,
                  11,
                  12,
                  13,
                  14,
                  15,
                >>),
              ),
            ]),
            <<"{}":utf8>>,
          ),
        ),
      )
      |> or_fail_with(
        "Expected the operation to retain all typed fields on a named Converse event",
      )
    }),
  ])
}

fn fixture(encoded: String) -> BitArray {
  let assert Ok(data) = base64_decode(encoded)
  data
}

fn fragments(data: BitArray, previous: List(BitArray)) -> List(BitArray) {
  case data {
    <<byte, rest:bits>> -> fragments(rest, [<<byte>>, ..previous])
    _ -> reverse(previous)
  }
}

fn splits(
  prefix: BitArray,
  rest: BitArray,
  previous: List(Result(List(BitArray), ProviderFailure)),
) -> List(Result(List(BitArray), ProviderFailure)) {
  let current = bedrock_frames([prefix, <<>>, rest])
  case rest {
    <<byte, tail:bits>> ->
      splits(<<prefix:bits, byte>>, tail, [current, ..previous])
    _ -> reverse([current, ..previous])
  }
}

fn read_event(data: BitArray) -> Result(Event, ProviderFailure) {
  let stream =
    create_stream(Nil, handle: fn(_, event) { Ok(ResponseReady(event)) })
  use final <- try(apply_chunk(stream, data))
  get_stream_result(final)
}
