//// Verify redaction through a consumer using only the package interface.

import dream_agent/config.{add_secret_text, create_config, validate_config}
import dream_agent/money.{microdollars}
import dream_agent/protection.{add_text, create_secrets, remove_secrets}
import dream_agent/trace.{
  AgentRun, Label, Measurement, SpanDescription, build_span, set_cost,
}
import dream_test/file.{delete, read, write}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{to_string, v7}
import gleam/dict.{from_list}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/json
import protection_fixture.{adapter, marker, outcome_error, payload, registry}
import snippets/protected_field.{protected_field}
import snippets/protected_registry.{protected_text}
import snippets/protected_span.{protected_span}

const succeeded =
  "{\"status\":\"done [secret]\",\"detail\":\"caller [secret] [secret] [secret]\",\"adjacent\":\"preserved\"}"

const failed =
  "{\"status\":\"Recording does not match the request\",\"detail\":\"caller [secret] [secret] [secret]\",\"adjacent\":\"preserved\"}"

pub fn tests() -> TestSuite {
  describe("Registered secret text", [
    it("leave an unregistered value unchanged", fn() {
      // Act
      let actual = remove_secrets("unmodified", create_secrets())

      // Assert
      actual
      |> should
      |> be_equal("unmodified")
      |> or_fail_with(
        "Expected the operation to leave an unregistered value unchanged",
      )
    }),
    it("keep an empty value from matching between characters", fn() {
      // Act
      let actual = remove_secrets("fine", create_secrets() |> add_text(""))

      // Assert
      actual
      |> should
      |> be_equal("fine")
      |> or_fail_with(
        "Expected the operation to keep an empty value from matching between characters",
      )
    }),
    it("leave an empty field empty", fn() {
      // Act
      let actual = protected_text("", registry())

      // Assert
      actual
      |> should
      |> be_equal("")
      |> or_fail_with("Expected the operation to leave an empty field empty")
    }),
    it("cover all occurrences at both boundaries", fn() {
      // Act
      let actual = protected_text(marker <> " middle " <> marker, registry())

      // Assert
      actual
      |> should
      |> be_equal("[secret] middle [secret]")
      |> or_fail_with(
        "Expected the operation to cover all occurrences at both boundaries",
      )
    }),
    it("keep different registry scopes independent", fn() {
      // Arrange
      let assert Ok(other) =
        create_config() |> add_secret_text("another") |> validate_config

      // Act
      let actual = #(
        protected_text(marker, registry()),
        protected_text(marker, other),
      )

      // Assert
      actual
      |> should
      |> be_equal(#("[secret]", marker))
      |> or_fail_with(
        "Expected the operation to keep different registry scopes independent",
      )
    }),
    it("register every repeated header", fn() {
      // Act
      let actual = protected_text("key-91d + key-84c", registry())

      // Assert
      actual
      |> should
      |> be_equal("[secret] + [secret]")
      |> or_fail_with(
        "Expected the operation to register every repeated header",
      )
    }),
    it("hide a scheme and its credential together", fn() {
      // Act
      let actual = protected_text("Bearer token-2f4", registry())

      // Assert
      actual
      |> should
      |> be_equal("[secret]")
      |> or_fail_with(
        "Expected the operation to hide a scheme and its credential together",
      )
    }),
    it("protect the credential apart from its authorization scheme", fn() {
      // Act
      let actual = protected_text("token-2f4", registry())

      // Assert
      actual
      |> should
      |> be_equal("[secret]")
      |> or_fail_with(
        "Expected the operation to protect the credential apart from its authorization scheme",
      )
    }),
    it("handle scheme-free authorization values", fn() {
      // Act
      let actual = protected_text("plain-86c", registry())

      // Assert
      actual
      |> should
      |> be_equal("[secret]")
      |> or_fail_with(
        "Expected the operation to handle scheme-free authorization values",
      )
    }),
    it("protect proxy credentials", fn() {
      // Act
      let actual = protected_text("proxy-5ad", registry())

      // Assert
      actual
      |> should
      |> be_equal("[secret]")
      |> or_fail_with("Expected the operation to protect proxy credentials")
    }),
    it("remove a marker straddling chunks before escaping JSON", fn() {
      // Act
      let actual =
        protected_field(
          ["say \"private-", "text-41", "b9e\"\nkey-84c"],
          adapter(),
          token: marker,
        )
        |> json.to_string

      // Assert
      actual
      |> should
      |> be_equal("\"say \\\"[secret]\\\"\\n[secret]\"")
      |> or_fail_with(
        "Expected the operation to remove a marker straddling chunks before escaping JSON",
      )
    }),
    it("retain the exact Unicode on both sides of a match", fn() {
      // Act
      let actual = remove_secrets("漢👁️🚲字", create_secrets() |> add_text("👁️🚲"))

      // Assert
      actual
      |> should
      |> be_equal("漢[secret]字")
      |> or_fail_with(
        "Expected the operation to retain the exact Unicode on both sides of a match",
      )
    }),
    it("honor literal punctuation and controls before encoding", fn() {
      // Act
      let actual =
        remove_secrets("x.*\n\"\\y", create_secrets() |> add_text(".*\n\"\\"))

      // Assert
      actual
      |> should
      |> be_equal("x[secret]y")
      |> or_fail_with(
        "Expected the operation to honor literal punctuation and controls before encoding",
      )
    }),
    it("keep adjacent independent matches separate", fn() {
      // Act
      let actual = remove_secrets("abab", create_secrets() |> add_text("ab"))

      // Assert
      actual
      |> should
      |> be_equal("[secret][secret]")
      |> or_fail_with(
        "Expected the operation to keep adjacent independent matches separate",
      )
    }),
    it("cover a self-overlapping value", fn() {
      // Act
      let actual =
        remove_secrets("xabababy", create_secrets() |> add_text("abab"))

      // Assert
      actual
      |> should
      |> be_equal("x[secret]y")
      |> or_fail_with(
        "Expected the operation to cover a self-overlapping value",
      )
    }),
    it("cover a nested prefix before its suffix", fn() {
      // Arrange
      let rules =
        create_secrets()
        |> add_text("abc")
        |> add_text("abcdef")
        |> add_text("def")

      // Act
      let actual = remove_secrets("abcdef!", rules)

      // Assert
      actual
      |> should
      |> be_equal("[secret]!")
      |> or_fail_with(
        "Expected the operation to cover a nested prefix before its suffix",
      )
    }),
    it("cover the full union in either registration order", fn() {
      // Arrange
      let first = create_secrets() |> add_text("abc") |> add_text("cde")
      let last = create_secrets() |> add_text("cde") |> add_text("abc")

      // Act
      let actual = #(
        remove_secrets("zabcde!", first),
        remove_secrets("zabcde!", last),
      )

      // Assert
      actual
      |> should
      |> be_equal(#("z[secret]!", "z[secret]!"))
      |> or_fail_with(
        "Expected the operation to cover the full union in either registration order",
      )
    }),
    it("avoid reprocessing replacement text", fn() {
      // Arrange
      let rules = create_secrets() |> add_text("abc") |> add_text("secret")

      // Act
      let actual = remove_secrets("abc", rules)

      // Assert
      actual
      |> should
      |> be_equal("[secret]")
      |> or_fail_with(
        "Expected the operation to avoid reprocessing replacement text",
      )
    }),
    it("treat repeated registrations as one occurrence", fn() {
      // Arrange
      let rules = create_secrets() |> add_text("abc") |> add_text("abc")

      // Act
      let actual = remove_secrets("abc", rules)

      // Assert
      actual
      |> should
      |> be_equal("[secret]")
      |> or_fail_with(
        "Expected the operation to treat repeated registrations as one occurrence",
      )
    }),
    it("send only protected fields on success", fn() {
      // Act
      let actual = deliver(Ok("done " <> marker))

      // Assert
      actual
      |> should
      |> be_equal(succeeded)
      |> or_fail_with(
        "Expected the operation to send only protected fields on success",
      )
    }),
    it("write only protected recording fields on success", fn() {
      // Act
      let actual = record(Ok("done " <> marker))

      // Assert
      actual
      |> should
      |> be_equal(Ok(succeeded))
      |> or_fail_with(
        "Expected the operation to write only protected recording fields on success",
      )
    }),
    it("filter the completed span and preserve cost on success", fn() {
      // Arrange
      let span =
        build_span(AgentRun("done " <> marker)) |> set_cost(microdollars(52))

      // Act
      let actual = protected_span(span, registry())

      // Assert
      actual
      |> should
      |> be_equal(SpanDescription(
        "v0.1.0",
        "invoke_agent done [secret]",
        from_list([
          #("gen_ai.operation.name", Label("invoke_agent")),
          #("gen_ai.agent.name", Label("done [secret]")),
          #("dream_agent.cost.microdollars", Measurement(52)),
        ]),
      ))
      |> or_fail_with(
        "Expected the operation to filter the completed span and preserve cost on success",
      )
    }),
    it("send only protected fields on failure", fn() {
      // Act
      let actual = deliver(Error(outcome_error()))

      // Assert
      actual
      |> should
      |> be_equal(failed)
      |> or_fail_with(
        "Expected the operation to send only protected fields on failure",
      )
    }),
    it("write only protected recording fields on failure", fn() {
      // Act
      let actual = record(Error(outcome_error()))

      // Assert
      actual
      |> should
      |> be_equal(Ok(failed))
      |> or_fail_with(
        "Expected the operation to write only protected recording fields on failure",
      )
    }),
    it("filter the completed span and preserve cost on failure", fn() {
      // Arrange
      let span =
        build_span(AgentRun("failed " <> "key-84c"))
        |> set_cost(microdollars(52))

      // Act
      let actual = protected_span(span, registry())

      // Assert
      actual
      |> should
      |> be_equal(SpanDescription(
        "v0.1.0",
        "invoke_agent failed [secret]",
        from_list([
          #("gen_ai.operation.name", Label("invoke_agent")),
          #("gen_ai.agent.name", Label("failed [secret]")),
          #("dream_agent.cost.microdollars", Measurement(52)),
        ]),
      ))
      |> or_fail_with(
        "Expected the operation to filter the completed span and preserve cost on failure",
      )
    }),
  ])
}

fn deliver(outcome) {
  let updates = new_subject()
  send(updates, payload(outcome))
  receive_forever(updates)
}

fn record(outcome) {
  let path = "build/" <> to_string(v7()) <> ".json"
  let assert Ok(Nil) = write(path, payload(outcome))
  let captured = read(path)
  let assert Ok(Nil) = delete(path)
  captured
}
