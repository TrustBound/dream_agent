//// Feed bytes to a real adapter callback through the public interface.

import dream_agent/failure.{ResponseUnreadable, StreamBroken}
import dream_agent/provider.{ServerEvent}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/bit_array.{from_string}
import gleam/list.{map, reverse}
import snippets/receive_events.{receive_events}

pub fn tests() -> TestSuite {
  describe("Provider event framing", [
    it("produce identical ordered events at every possible split", fn() {
      // Arrange
      let splits = split_chunks(all_events(), <<>>, [])
      let expected =
        map(splits, fn(_) {
          Ok([
            ServerEvent("part", "opaque:1", "a🙌\nb"),
            ServerEvent("message", "opaque:1", "two"),
          ])
        })

      // Act
      let actual = map(splits, receive_events)

      // Assert
      actual
      |> should
      |> be_equal(expected)
      |> or_fail_with(
        "Expected the operation to produce identical ordered events at every possible split",
      )
    }),
    it("read an ordered response from one chunk", fn() {
      // Arrange
      let chunks = [all_events()]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          ServerEvent("part", "opaque:1", "a🙌\nb"),
          ServerEvent("message", "opaque:1", "two"),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to read an ordered response from one chunk",
      )
    }),
    it("read the same response when every byte arrives separately", fn() {
      // Arrange
      let chunks = [<<>>, ..individual_bytes(all_events(), [])]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          ServerEvent("part", "opaque:1", "a🙌\nb"),
          ServerEvent("message", "opaque:1", "two"),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to read the same response when every byte arrives separately",
      )
    }),
    it("preserve a return and line feed pair across empty chunks", fn() {
      // Arrange
      let chunks = [
        from_string("data: a\r"),
        <<>>,
        from_string("\ndata: b\r"),
        from_string("\n\r"),
        from_string("\n"),
        end_event(),
      ]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Ok([ServerEvent("message", "", "a\nb")]))
      |> or_fail_with(
        "Expected the operation to preserve a return and line feed pair across empty chunks",
      )
    }),
    it("accept lone carriage returns", fn() {
      // Arrange
      let chunks = [from_string("data: first\r\rdata: next\r\r"), end_event()]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          ServerEvent("message", "", "first"),
          ServerEvent("message", "", "next"),
        ]),
      )
      |> or_fail_with("Expected the operation to accept lone carriage returns")
    }),
    it("preserve an empty data line", fn() {
      // Arrange
      let chunks = [from_string("data\n\n"), end_event()]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Ok([ServerEvent("message", "", "")]))
      |> or_fail_with("Expected the operation to preserve an empty data line")
    }),
    it("remove only one leading space and keep later colons", fn() {
      // Arrange
      let chunks = [from_string("data:  keep:  this  \n\n"), end_event()]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Ok([ServerEvent("message", "", " keep:  this  ")]))
      |> or_fail_with(
        "Expected the operation to remove only one leading space and keep later colons",
      )
    }),
    it("keep leading and trailing blank data lines", fn() {
      // Arrange
      let chunks = [from_string("data:\ndata:x\ndata:\n\n"), end_event()]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Ok([ServerEvent("message", "", "\nx\n")]))
      |> or_fail_with(
        "Expected the operation to keep leading and trailing blank data lines",
      )
    }),
    it("ignore comments unknown fields and connection hints", fn() {
      // Arrange
      let chunks = [
        from_string(": hi\nretry: 912\nData: not data\nignored\n\n"),
        end_event(),
      ]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Ok([]))
      |> or_fail_with(
        "Expected the operation to ignore comments unknown fields and connection hints",
      )
    }),
    it("reset the event name after a block with no data", fn() {
      // Arrange
      let chunks = [
        from_string("event: fault\n\ndata: actual\n\n"),
        end_event(),
      ]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Ok([ServerEvent("message", "", "actual")]))
      |> or_fail_with(
        "Expected the operation to reset the event name after a block with no data",
      )
    }),
    it("honor the last name in a block", fn() {
      // Arrange
      let chunks = [
        from_string("event: fault\nevent: delta\ndata: value\n\n"),
        end_event(),
      ]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Ok([ServerEvent("delta", "", "value")]))
      |> or_fail_with(
        "Expected the operation to honor the last name in a block",
      )
    }),
    it("retain an ID across blocks then clear it explicitly", fn() {
      // Arrange
      let chunks = [
        from_string("id: x\n\ndata: one\n\nid\ndata: two\n\n"),
        end_event(),
      ]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          ServerEvent("message", "x", "one"),
          ServerEvent("message", "", "two"),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to retain an ID across blocks then clear it explicitly",
      )
    }),
    it("ignore an ID containing a null character", fn() {
      // Arrange
      let chunks = [
        from_string("id: x\nid: y\u{0000}z\ndata: value\n\n"),
        end_event(),
      ]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Ok([ServerEvent("message", "x", "value")]))
      |> or_fail_with(
        "Expected the operation to ignore an ID containing a null character",
      )
    }),
    it("preserve a byte order mark inside data", fn() {
      // Arrange
      let chunks = [from_string("data: \u{feff}text\n\n"), end_event()]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Ok([ServerEvent("message", "", "\u{feff}text")]))
      |> or_fail_with(
        "Expected the operation to preserve a byte order mark inside data",
      )
    }),
    it("recognize a terminal event with no prior data", fn() {
      // Arrange
      let chunks = [end_event()]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Ok([]))
      |> or_fail_with(
        "Expected the operation to recognize a terminal event with no prior data",
      )
    }),
    it("accept trailing comments after the final message", fn() {
      // Arrange
      let chunks = [end_event(), from_string(": ping\n\n")]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Ok([]))
      |> or_fail_with(
        "Expected the operation to accept trailing comments after the final message",
      )
    }),
    it("refuse an empty transport", fn() {
      // Arrange
      let chunks = []

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamBroken("Missing terminal event")))
      |> or_fail_with("Expected the operation to refuse an empty transport")
    }),
    it("reject a complete delta without a terminal event", fn() {
      // Arrange
      let chunks = [from_string("data: partial\n\n")]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamBroken("Missing terminal event")))
      |> or_fail_with(
        "Expected the operation to reject a complete delta without a terminal event",
      )
    }),
    it("reject the terminal marker without its blank line", fn() {
      // Arrange
      let chunks = [from_string("event: finish\ndata: done\n")]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamBroken("Unfinished server event")))
      |> or_fail_with(
        "Expected the operation to reject the terminal marker without its blank line",
      )
    }),
    it("reject a split final line even after a complete message", fn() {
      // Arrange
      let chunks = [end_event(), from_string("data: unwritten")]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamBroken("Unfinished server event")))
      |> or_fail_with(
        "Expected the operation to reject a split final line even after a complete message",
      )
    }),
    it("reject a pending named event even without data", fn() {
      // Arrange
      let chunks = [end_event(), from_string("event: more\n")]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamBroken("Unfinished server event")))
      |> or_fail_with(
        "Expected the operation to reject a pending named event even without data",
      )
    }),
    it("reject a broken character at the end of a response", fn() {
      // Arrange
      let chunks = [from_string("data: "), <<240, 159>>]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Error(StreamBroken("Unfinished server event")))
      |> or_fail_with(
        "Expected the operation to reject a broken character at the end of a response",
      )
    }),
    it("keep malformed input out of an error returned by the decoder", fn() {
      // Arrange
      let chunks = [from_string("data: secret"), <<255, 10, 10>>, end_event()]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Invalid UTF-8 in server event")))
      |> or_fail_with(
        "Expected the operation to keep malformed input out of an error returned by the decoder",
      )
    }),
    it("reject a partial byte", fn() {
      // Arrange
      let chunks = [<<1:size(1)>>]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Expected a byte stream")))
      |> or_fail_with("Expected the operation to reject a partial byte")
    }),
    it("reject data after the adapter declares a terminal event", fn() {
      // Arrange
      let chunks = [end_event(), from_string("data: unexpected\n\n")]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Data after terminal event")))
      |> or_fail_with(
        "Expected the operation to reject data after the adapter declares a terminal event",
      )
    }),
    it("preserve a failure reported by the adapter", fn() {
      // Arrange
      let chunks = [from_string("event: fault\ndata: private\n\n"), end_event()]

      // Act
      let actual = receive_events(chunks)

      // Assert
      actual
      |> should
      |> be_equal(Error(ResponseUnreadable("Invalid example response")))
      |> or_fail_with(
        "Expected the operation to preserve a failure reported by the adapter",
      )
    }),
  ])
}

fn all_events() -> BitArray {
  from_string(
    "\u{feff}id: opaque:1\r\nevent: part\r\ndata: a🙌\n: keep-alive\ndata:b\n\ndata: two\r\revent: finish\ndata: done\n\n",
  )
}

fn end_event() -> BitArray {
  from_string("event: finish\ndata: done\n\n")
}

fn individual_bytes(
  data: BitArray,
  previous: List(BitArray),
) -> List(BitArray) {
  case data {
    <<byte, rest:bits>> -> individual_bytes(rest, [<<byte>>, ..previous])
    _ -> reverse(previous)
  }
}

fn split_chunks(
  remaining: BitArray,
  prefix: BitArray,
  previous: List(List(BitArray)),
) -> List(List(BitArray)) {
  let current = [[prefix, remaining], ..previous]
  case remaining {
    <<byte, rest:bits>> -> split_chunks(rest, <<prefix:bits, byte>>, current)
    _ -> current
  }
}
