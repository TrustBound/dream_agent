//// Compare the emitted JSON with independently written wire expectations.

import dream_agent/error.{AgentError, ConfigInvalid}
import dream_agent/failure.{
  DuplicateChoice, DuplicateField, InvalidFieldContinuation,
}
import dream_agent/schema.{
  type Schema, add_optional_field, build_schema, enum_schema, field,
  integer_schema, list_schema, schema_to_json, string_schema,
}
import dream_errors.{Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/json.{to_string}
import gleam/option.{type Option, None}
import gleam/result.{map}
import snippets/choices.{type Verdict, verdicts}
import snippets/document.{document}
import snippets/refund.{type RefundInput, refund_input}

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
