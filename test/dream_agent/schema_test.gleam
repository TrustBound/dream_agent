//// Compare the emitted JSON with independently written wire expectations.

import dream_agent/error.{AgentError}
import dream_agent/failure.{
  ChangedDefinition, DuplicateChoice, DuplicateField, Field, Index,
  InvalidFieldContinuation, MalformedJson, MissingField, SchemaFault,
  UnexpectedField, UnknownChoice, WrongType,
}
import dream_agent/outcome.{AnswerInvalid, ConfigInvalid}
import dream_agent/schema.{
  type Schema, add_optional_field, build_schema, enum_schema, field,
  integer_schema, list_schema, parse_input, schema_to_json, string_schema,
}
import dream_errors.{Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/dynamic/decode.{DecodeError}
import gleam/json.{UnexpectedEndOfInput, to_string}
import gleam/option.{type Option, None, Some}
import gleam/result.{map}
import snippets/answers.{answers}
import snippets/choices.{type Verdict, Approve, Block, Escalate, verdicts}
import snippets/document.{document}
import snippets/refund.{type RefundInput, RefundInput, refund_input}

pub fn tests() -> TestSuite {
  describe("JSON Schema generation", [
    it("emit an integer root from the guide", fn() {
      // Act
      let actual = map(document(), to_string)

      // Assert
      actual
      |> should
      |> be_equal(Ok("{\"type\":\"integer\"}"))
      |> or_fail_with(
        "Expected the operation to emit an integer root from the guide",
      )
    }),
    it("describe a string without an implicit value", fn() {
      // Act
      let actual = map(schema_to_json(string_schema()), to_string)

      // Assert
      actual
      |> should
      |> be_equal(Ok("{\"type\":\"string\"}"))
      |> or_fail_with(
        "Expected the operation to describe a string without an implicit value",
      )
    }),
    it("keep the optional note out of the required refund fields", fn() {
      // Act
      let actual = map(schema_to_json(refund_input()), to_string)

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"type\":\"object\",\"properties\":{\"order_id\":{\"description\":\"The order to refund\",\"type\":\"string\"},\"amount_cents\":{\"description\":\"Amount in cents\",\"type\":\"integer\"},\"note\":{\"description\":\"Shown to the approver\",\"type\":\"string\"}},\"required\":[\"order_id\",\"amount_cents\"],\"additionalProperties\":false}",
      ))
      |> or_fail_with(
        "Expected the operation to keep the optional note out of the required refund fields",
      )
    }),
    it("retain the wire labels and order of the verdicts", fn() {
      // Act
      let actual = map(schema_to_json(verdicts()), to_string)

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"type\":\"array\",\"items\":{\"type\":\"string\",\"enum\":[\"approve\",\"block\",\"escalate\"]}}",
      ))
      |> or_fail_with(
        "Expected the operation to retain the wire labels and order of the verdicts",
      )
    }),
    it("close both the parent and nested refund objects", fn() {
      // Act
      let actual = map(schema_to_json(batch()), to_string)

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"type\":\"object\",\"properties\":{\"refunds\":{\"description\":\"Refund requests\",\"type\":\"array\",\"items\":{\"type\":\"object\",\"properties\":{\"order_id\":{\"description\":\"The order to refund\",\"type\":\"string\"},\"amount_cents\":{\"description\":\"Amount in cents\",\"type\":\"integer\"},\"note\":{\"description\":\"Shown to the approver\",\"type\":\"string\"}},\"required\":[\"order_id\",\"amount_cents\"],\"additionalProperties\":false}},\"results\":{\"description\":\"Approval history\",\"type\":\"array\",\"items\":{\"type\":\"string\",\"enum\":[\"approve\",\"block\",\"escalate\"]}}},\"required\":[\"refunds\"],\"additionalProperties\":false}",
      ))
      |> or_fail_with(
        "Expected the operation to close both the parent and nested refund objects",
      )
    }),
    it("allow an empty record without extra fields", fn() {
      // Act
      let actual = map(schema_to_json(build_schema(Nil)), to_string)

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"type\":\"object\",\"properties\":{},\"required\":[],\"additionalProperties\":false}",
      ))
      |> or_fail_with(
        "Expected the operation to allow an empty record without extra fields",
      )
    }),
    it("encode a list of lists", fn() {
      // Act
      let actual =
        map(
          schema_to_json(list_schema(list_schema(integer_schema()))),
          to_string,
        )

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"type\":\"array\",\"items\":{\"type\":\"array\",\"items\":{\"type\":\"integer\"}}}",
      ))
      |> or_fail_with("Expected the operation to encode a list of lists")
    }),
    it("escape property names and descriptions as JSON", fn() {
      // Act
      let actual = map(schema_to_json(escaped()), to_string)

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"type\":\"object\",\"properties\":{\"a\\\"b\":{\"description\":\"Line one\\nLine two\",\"type\":\"string\"}},\"required\":[],\"additionalProperties\":false}",
      ))
      |> or_fail_with(
        "Expected the operation to escape property names and descriptions as JSON",
      )
    }),
    it("distinguish identically named fields in separate objects", fn() {
      // Act
      let actual = map(schema_to_json(repeated()), to_string)

      // Assert
      actual
      |> should
      |> be_equal(Ok(
        "{\"type\":\"object\",\"properties\":{\"note\":{\"description\":\"Inner object\",\"type\":\"object\",\"properties\":{\"order_id\":{\"description\":\"The order to refund\",\"type\":\"string\"},\"amount_cents\":{\"description\":\"Amount in cents\",\"type\":\"integer\"},\"note\":{\"description\":\"Shown to the approver\",\"type\":\"string\"}},\"required\":[\"order_id\",\"amount_cents\"],\"additionalProperties\":false}},\"required\":[\"note\"],\"additionalProperties\":false}",
      ))
      |> or_fail_with(
        "Expected the operation to distinguish identically named fields in separate objects",
      )
    }),
    it("name a repeated field even when its presence changes", fn() {
      // Act
      let actual = schema_to_json(duplicate())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema definition",
          AgentError(None, None, ConfigInvalid(DuplicateField("name"))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to name a repeated field even when its presence changes",
      )
    }),
    it("reject an ambiguous enum label", fn() {
      // Act
      let actual = schema_to_json(enum_schema(#("go", True), [#("go", False)]))

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema definition",
          AgentError(None, None, ConfigInvalid(DuplicateChoice("go"))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject an ambiguous enum label",
      )
    }),
    it("preserve the invalid field inside a list and parent", fn() {
      // Act
      let actual = schema_to_json(failed_parent())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema definition",
          AgentError(None, None, ConfigInvalid(DuplicateField("name"))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to preserve the invalid field inside a list and parent",
      )
    }),
    it("name the innermost field when its continuation returns a scalar", fn() {
      // Act
      let actual = schema_to_json(bad_finish())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema definition",
          AgentError(
            None,
            None,
            ConfigInvalid(InvalidFieldContinuation("inner")),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to name the innermost field when its continuation returns a scalar",
      )
    }),
  ])
}

pub fn reading() -> TestSuite {
  describe("Typed input", [
    it("read the actual amount in the guide", fn() {
      // Act
      let actual = answers()

      // Assert
      actual
      |> should
      |> be_equal(Ok(250))
      |> or_fail_with(
        "Expected the operation to read the actual amount in the guide",
      )
    }),
    it("read nested records with present and absent notes in order", fn() {
      // Arrange
      let input =
        "{\"refunds\":[{\"order_id\":\"r1\",\"amount_cents\":520},{\"order_id\":\"r2\",\"amount_cents\":10,\"note\":\"ok\"}],\"results\":[\"block\",\"escalate\",\"approve\"]}"

      // Act
      let actual = parse_input(input, using: batch())

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(#(
          [RefundInput("r1", 520, None), RefundInput("r2", 10, Some("ok"))],
          Some([Block, Escalate, Approve]),
        )),
      )
      |> or_fail_with(
        "Expected the operation to read nested records with present and absent notes in order",
      )
    }),
    it("distinguish an empty optional list from an absent one", fn() {
      // Arrange
      let input = "{\"refunds\":[],\"results\":[]}"

      // Act
      let actual = parse_input(input, using: batch())

      // Assert
      actual
      |> should
      |> be_equal(Ok(#([], Some([]))))
      |> or_fail_with(
        "Expected the operation to distinguish an empty optional list from an absent one",
      )
    }),
    it("accept absent results on a batch", fn() {
      // Arrange
      let input = "{\"refunds\":[]}"

      // Act
      let actual = parse_input(input, using: batch())

      // Assert
      actual
      |> should
      |> be_equal(Ok(#([], None)))
      |> or_fail_with(
        "Expected the operation to accept absent results on a batch",
      )
    }),
    it("read an empty object", fn() {
      // Arrange
      let input = "{}"

      // Act
      let actual = parse_input(input, using: build_schema(9))

      // Assert
      actual
      |> should
      |> be_equal(Ok(9))
      |> or_fail_with("Expected the operation to read an empty object")
    }),
    it("keep each nested key and array index on a wrong amount", fn() {
      // Arrange
      let input =
        "{\"refunds\":[{\"order_id\":\"r1\",\"amount_cents\":520},{\"order_id\":\"r2\",\"amount_cents\":\"250\",\"note\":\"ok\"}]}"

      // Act
      let actual = parse_input(input, using: batch())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault(
              [Field("refunds"), Index(1), Field("amount_cents")],
              WrongType([DecodeError("Int", "String", [])]),
            )),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to keep each nested key and array index on a wrong amount",
      )
    }),
    it("reject a missing required field", fn() {
      // Arrange
      let input = "{\"order_id\":\"r1\"}"

      // Act
      let actual = parse_input(input, using: refund_input())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault([Field("amount_cents")], MissingField)),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject a missing required field",
      )
    }),
    it("reject null in a present optional string", fn() {
      // Arrange
      let input = "{\"order_id\":\"r1\",\"amount_cents\":520,\"note\":null}"

      // Act
      let actual = parse_input(input, using: refund_input())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault(
              [Field("note")],
              WrongType([DecodeError("String", "Nil", [])]),
            )),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject null in a present optional string",
      )
    }),
    it("reject unknown enum labels inside optional lists", fn() {
      // Arrange
      let input = "{\"refunds\":[],\"results\":[\"approve\",\"delayed\"]}"

      // Act
      let actual = parse_input(input, using: batch())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault(
              [Field("results"), Index(1)],
              UnknownChoice,
            )),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject unknown enum labels inside optional lists",
      )
    }),
    it("distinguish the wrong label type from an unknown label", fn() {
      // Arrange
      let input = "[true]"

      // Act
      let actual = parse_input(input, using: verdicts())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault(
              [Index(0)],
              WrongType([DecodeError("String", "Bool", [])]),
            )),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to distinguish the wrong label type from an unknown label",
      )
    }),
    it("preserve literal punctuation in unexpected nested keys", fn() {
      // Arrange
      let input =
        "{\"refunds\":[{\"order_id\":\"r1\",\"amount_cents\":520,\"foo.0\":true}]}"

      // Act
      let actual = parse_input(input, using: batch())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault(
              [Field("refunds"), Index(0), Field("foo.0")],
              UnexpectedField,
            )),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to preserve literal punctuation in unexpected nested keys",
      )
    }),
    it("reject a list where the empty object was declared", fn() {
      // Arrange
      let input = "[]"

      // Act
      let actual = parse_input(input, using: build_schema(9))

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault(
              [],
              WrongType([DecodeError("Dict", "List", [])]),
            )),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject a list where the empty object was declared",
      )
    }),
    it("reject a fractional amount", fn() {
      // Arrange
      let input = "1.2"

      // Act
      let actual = parse_input(input, using: integer_schema())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault(
              [],
              WrongType([DecodeError("Int", "Float", [])]),
            )),
          ),
        )),
      )
      |> or_fail_with("Expected the operation to reject a fractional amount")
    }),
    it("retain the parser cause on an unfinished document", fn() {
      // Arrange
      let input = "{"

      // Act
      let actual = parse_input(input, using: batch())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault([], MalformedJson(UnexpectedEndOfInput))),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to retain the parser cause on an unfinished document",
      )
    }),
    it("reject a continuation that changes the field sequence", fn() {
      // Arrange
      let input = "{\"key\":\"skip\"}"

      // Act
      let actual = parse_input(input, using: changing())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema input",
          AgentError(
            None,
            None,
            AnswerInvalid(SchemaFault([], ChangedDefinition)),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject a continuation that changes the field sequence",
      )
    }),
    it("report an invalid definition before reading any input", fn() {
      // Arrange
      let input = "{"

      // Act
      let actual = parse_input(input, using: bad_finish())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema definition",
          AgentError(
            None,
            None,
            ConfigInvalid(InvalidFieldContinuation("inner")),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to report an invalid definition before reading any input",
      )
    }),
  ])
}

fn changing() -> Schema(String) {
  use key <- field("key", string_schema(), "Key")
  case key {
    "skip" -> string_schema()
    _ -> build_schema(key)
  }
}

fn batch() -> Schema(#(List(RefundInput), Option(List(Verdict)))) {
  use refunds <- field(
    "refunds",
    list_schema(refund_input()),
    "Refund requests",
  )
  use results <- add_optional_field("results", verdicts(), "Approval history")
  build_schema(#(refunds, results))
}

fn escaped() -> Schema(Option(String)) {
  use value <- add_optional_field("a\"b", string_schema(), "Line one\nLine two")
  build_schema(value)
}

fn repeated() -> Schema(RefundInput) {
  use input <- field("note", refund_input(), "Inner object")
  build_schema(input)
}

fn duplicate() -> Schema(#(String, Option(Int))) {
  use first <- field("name", string_schema(), "First declaration")
  use second <- add_optional_field(
    "name",
    integer_schema(),
    "Second declaration",
  )
  build_schema(#(first, second))
}

fn failed_parent() -> Schema(List(#(String, Option(Int)))) {
  use children <- field("rows", list_schema(duplicate()), "Invalid children")
  build_schema(children)
}

fn bad_finish() -> Schema(String) {
  use _outer <- field("outer", string_schema(), "Outer field")
  use _inner <- field("inner", integer_schema(), "Inner field")
  string_schema()
}
