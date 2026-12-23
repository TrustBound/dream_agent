//// Exercise only the public invocation, policy and observation interfaces.

import dream_access.{Actor, ForPerson, Principal, create_agent_ref}
import dream_agent/action.{
  type ActionRef, type Lookup, type LookupContext, ActionRef, ActionRevision,
  AttemptId, BusinessPrecondition, DestinationCapabilities, Inconclusive,
  LookupContext, Observed, Unsupported,
}
import dream_agent/error.{AgentError}
import dream_agent/failure.{
  DuplicateChoice, Field, MalformedJson, SchemaFault, UnexpectedField,
}
import dream_agent/goal.{EvidenceRef}
import dream_agent/identity.{RunId}
import dream_agent/message.{ResultText}
import dream_agent/outcome.{AnswerInvalid, ConfigInvalid}
import dream_agent/provider.{type ToolDefinition}
import dream_agent/schema.{enum_schema, integer_schema}
import dream_agent/tool.{
  type Tool, type ToolCall, type ToolFailure, type ToolOutput, Idempotent,
  IdempotentByKey, NotIdempotent, Rejected, RetryWith, Returned, ToolCall,
  ToolContract, ToolFailure, ToolOutput, get_contract, get_definition,
  run_lookup, run_tool, set_action_status, set_destination_capabilities,
  set_idempotency, text_output, tool,
}
import dream_errors.{Invalid}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{max, namespace_dns, namespace_url, nil}
import gleam/dict.{from_list, new}
import gleam/json.{UnexpectedEndOfInput, string, to_string}
import gleam/option.{None, Some}
import gleam/result.{map}
import snippets/advertisement.{advertisement}
import snippets/echo_tool.{echo_tool}
import snippets/guarantees.{guarantees}
import snippets/invocation.{invocation}
import snippets/observation.{observation}
import snippets/refund.{refund_input}
import snippets/status_reader.{type Receipts, status_reader}
import snippets/structured_output.{structured_output}

pub fn tests() -> TestSuite {
  describe("Typed tools", [
    it("advertise only the provider definition", fn() {
      // Act
      let actual = map(advertisement(echo_tool()), describe_definition)

      // Assert
      actual
      |> should
      |> be_equal(Ok(#("greet", "Greet a person", "{\"type\":\"string\"}")))
      |> or_fail_with(
        "Expected the operation to advertise only the provider definition",
      )
    }),
    it("mark a read independently of idempotency and status support", fn() {
      // Act
      let actual = get_contract(echo_tool())

      // Assert
      actual
      |> should
      |> be_equal(ToolContract(True, NotIdempotent, None, False))
      |> or_fail_with(
        "Expected the operation to mark a read independently of idempotency and status support",
      )
    }),
    it(
      "keep an undeclared destination distinct from an explicit refusal of guarantees",
      fn() {
        // Act
        let actual = get_contract(blocked())

        // Assert
        actual
        |> should
        |> be_equal(ToolContract(False, NotIdempotent, None, False))
        |> or_fail_with(
          "Expected the operation to keep an undeclared destination distinct from an explicit refusal of guarantees",
        )
      },
    ),
    it("report a repeatable operation without a destination promise", fn() {
      // Arrange
      let operation = blocked() |> set_idempotency(Idempotent)

      // Act
      let actual = get_contract(operation)

      // Assert
      actual
      |> should
      |> be_equal(ToolContract(False, Idempotent, None, False))
      |> or_fail_with(
        "Expected the operation to report a repeatable operation without a destination promise",
      )
    }),
    it("derive lookup availability from registration", fn() {
      // Arrange
      let operation = status_reader(blocked())

      // Act
      let actual = get_contract(operation)

      // Assert
      actual
      |> should
      |> be_equal(ToolContract(False, NotIdempotent, None, True))
      |> or_fail_with(
        "Expected the operation to derive lookup availability from registration",
      )
    }),
    it("report duplicate detection alone independently of a handler key", fn() {
      // Arrange
      let destination = DestinationCapabilities(True, False)

      // Act
      let actual = guarantees(blocked(), destination)

      // Assert
      actual
      |> should
      |> be_equal(ToolContract(False, IdempotentByKey, Some(destination), False))
      |> or_fail_with(
        "Expected the operation to report duplicate detection alone independently of a handler key",
      )
    }),
    it(
      "report stale write rejection alone independently of a handler key",
      fn() {
        // Arrange
        let destination = DestinationCapabilities(False, True)

        // Act
        let actual = guarantees(blocked(), destination)

        // Assert
        actual
        |> should
        |> be_equal(ToolContract(
          False,
          IdempotentByKey,
          Some(destination),
          False,
        ))
        |> or_fail_with(
          "Expected the operation to report stale write rejection alone independently of a handler key",
        )
      },
    ),
    it(
      "report both destination guarantees independently of a handler key",
      fn() {
        // Arrange
        let destination = DestinationCapabilities(True, True)

        // Act
        let actual = guarantees(blocked(), destination)

        // Assert
        actual
        |> should
        |> be_equal(ToolContract(
          False,
          IdempotentByKey,
          Some(destination),
          False,
        ))
        |> or_fail_with(
          "Expected the operation to report both destination guarantees independently of a handler key",
        )
      },
    ),
    it(
      "report neither destination guarantee independently of a handler key",
      fn() {
        // Arrange
        let destination = DestinationCapabilities(False, False)

        // Act
        let actual = guarantees(blocked(), destination)

        // Assert
        actual
        |> should
        |> be_equal(ToolContract(
          False,
          IdempotentByKey,
          Some(destination),
          False,
        ))
        |> or_fail_with(
          "Expected the operation to report neither destination guarantee independently of a handler key",
        )
      },
    ),
    it("keep status support when destination capabilities change", fn() {
      // Arrange
      let destination = DestinationCapabilities(False, True)
      let operation =
        status_reader(blocked()) |> set_destination_capabilities(destination)

      // Act
      let actual = get_contract(operation)

      // Assert
      actual
      |> should
      |> be_equal(ToolContract(False, NotIdempotent, Some(destination), True))
      |> or_fail_with(
        "Expected the operation to keep status support when destination capabilities change",
      )
    }),
    it(
      "supply a different service to the same registered tool on a later call",
      fn() {
        // Arrange
        let operation = echo_tool()
        let call = original_call()
        let previous = invocation(operation, call, "Hello", "\"Lee\"")

        // Act
        let actual = #(
          previous,
          invocation(operation, call, "Bonjour", "\"Lee\""),
        )

        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok(Returned(ToolOutput([ResultText("Hello Lee")]))),
          Ok(Returned(ToolOutput([ResultText("Bonjour Lee")]))),
        ))
        |> or_fail_with(
          "Expected the operation to supply a different service to the same registered tool on a later call",
        )
      },
    ),
    it("forward the typed input and every invocation fact to the handler", fn() {
      // Arrange
      let operation =
        tool(
          name: "verify",
          description: "Verify facts",
          input: integer_schema(),
          run: verify_context,
        )
      let call = original_call()

      // Act
      let actual = run_tool(operation, call, call, arguments: "50")

      // Assert
      actual
      |> should
      |> be_equal(Ok(Returned(ToolOutput([ResultText("verified")]))))
      |> or_fail_with(
        "Expected the operation to forward the typed input and every invocation fact to the handler",
      )
    }),
    it("encode a JSON tool result exactly once", fn() {
      // Act
      let actual = structured_output(50)

      // Assert
      actual
      |> should
      |> be_equal(ToolOutput([ResultText("{\"amount\":50}")]))
      |> or_fail_with(
        "Expected the operation to encode a JSON tool result exactly once",
      )
    }),
    it("reject truncated arguments without calling the handler", fn() {
      // Act
      let actual = run_tool(blocked(), original_call(), new(), arguments: "{")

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
        "Expected the operation to reject truncated arguments without calling the handler",
      )
    }),
    it(
      "reject an unexpected field before the integration receives a refund",
      fn() {
        // Arrange
        let operation =
          tool(
            name: "refund",
            description: "Record a refund",
            input: refund_input(),
            run: unexpected_write,
          )
        let raw = "{\"order_id\":\"a\",\"amount_cents\":50,\"force\":true}"

        // Act
        let actual = run_tool(operation, original_call(), new(), arguments: raw)

        // Assert
        actual
        |> should
        |> be_equal(
          Error(Invalid(
            "Invalid schema input",
            AgentError(
              None,
              None,
              AnswerInvalid(SchemaFault([Field("force")], UnexpectedField)),
            ),
          )),
        )
        |> or_fail_with(
          "Expected the operation to reject an unexpected field before the integration receives a refund",
        )
      },
    ),
    it("preserve configuration errors before advertising the tool", fn() {
      // Arrange
      let operation =
        tool(
          name: "bad",
          description: "Invalid schema",
          input: enum_schema(#("a", True), [#("a", False)]),
          run: unexpected_write,
        )

      // Act
      let actual = get_definition(operation)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema definition",
          AgentError(None, None, ConfigInvalid(DuplicateChoice("a"))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to preserve configuration errors before advertising the tool",
      )
    }),
    it("prevent direct invocation of a malformed tool schema", fn() {
      // Arrange
      let operation =
        tool(
          name: "bad",
          description: "Invalid schema",
          input: enum_schema(#("a", True), [#("a", False)]),
          run: unexpected_write,
        )

      // Act
      let actual =
        run_tool(operation, original_call(), new(), arguments: "false")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Invalid schema definition",
          AgentError(None, None, ConfigInvalid(DuplicateChoice("a"))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to prevent direct invocation of a malformed tool schema",
      )
    }),
    it("retain a handler refusal", fn() {
      // Arrange
      let operation =
        tool(
          name: "withdraw",
          description: "Withdraw",
          input: integer_schema(),
          run: refusal,
        )
      let failure = ToolFailure("Changed")

      // Act
      let actual =
        run_tool(operation, original_call(), failure, arguments: "50")

      // Assert
      actual
      |> should
      |> be_equal(Ok(Rejected(failure)))
      |> or_fail_with("Expected the operation to retain a handler refusal")
    }),
    it("return a correction request without scheduling another call", fn() {
      // Arrange
      let operation =
        tool(
          name: "withdraw",
          description: "Withdraw",
          input: integer_schema(),
          run: refusal,
        )
      let failure = RetryWith("Correct input")

      // Act
      let actual =
        run_tool(operation, original_call(), failure, arguments: "50")

      // Assert
      actual
      |> should
      |> be_equal(Ok(Rejected(failure)))
      |> or_fail_with(
        "Expected the operation to return a correction request without scheduling another call",
      )
    }),
    it("report unsupported lookup without running the write", fn() {
      // Act
      let actual = run_lookup(blocked(), ActionRef(nil), context(), new())

      // Assert
      actual
      |> should
      |> be_equal(Returned(Unsupported))
      |> or_fail_with(
        "Expected the operation to report unsupported lookup without running the write",
      )
    }),
    it("preserve the receipt for an observed action", fn() {
      // Arrange
      let operation = status_reader(blocked())
      let key = ActionRef(nil)
      let receipts = from_list([#(key, EvidenceRef(max))])

      // Act
      let actual = observation(operation, key, context(), receipts)

      // Assert
      actual
      |> should
      |> be_equal(Returned(Observed([EvidenceRef(max)])))
      |> or_fail_with(
        "Expected the operation to preserve the receipt for an observed action",
      )
    }),
    it("treat evidence for a different action as inconclusive", fn() {
      // Arrange
      let operation = status_reader(blocked())
      let receipts = from_list([#(ActionRef(nil), EvidenceRef(max))])

      // Act
      let actual = observation(operation, ActionRef(max), context(), receipts)

      // Assert
      actual
      |> should
      |> be_equal(Returned(Inconclusive([])))
      |> or_fail_with(
        "Expected the operation to treat evidence for a different action as inconclusive",
      )
    }),
    it("keep a lookup failure distinct from an unsupported read", fn() {
      // Arrange
      let operation = blocked() |> set_action_status(read: read_failure)

      // Act
      let actual = run_lookup(operation, ActionRef(nil), context(), new())

      // Assert
      actual
      |> should
      |> be_equal(Rejected(ToolFailure("Unavailable")))
      |> or_fail_with(
        "Expected the operation to keep a lookup failure distinct from an unsupported read",
      )
    }),
    it("pass the reference and exact authorized read context", fn() {
      // Arrange
      let operation = blocked() |> set_action_status(read: verify_read)

      // Act
      let actual =
        run_lookup(operation, ActionRef(namespace_url), context(), new())

      // Assert
      actual
      |> should
      |> be_equal(Returned(Observed([EvidenceRef(max)])))
      |> or_fail_with(
        "Expected the operation to pass the reference and exact authorized read context",
      )
    }),
    it(
      "keep the same intent after a new run and attempt change the provider call",
      fn() {
        // Arrange
        let operation =
          tool(
            name: "refund",
            description: "Identify the intended refund",
            input: integer_schema(),
            run: use_action,
          )
        let first = original_call()
        let previous = run_tool(operation, first, Nil, arguments: "50")
        let second =
          ToolCall(
            ..first,
            run_id: RunId(max),
            attempt: AttemptId(max),
            call_id: "new-use",
          )

        // Act
        let actual = #(
          previous,
          run_tool(operation, second, Nil, arguments: "50"),
        )

        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok(
            Returned(
              ToolOutput([ResultText("6ba7b811-9dad-11d1-80b4-00c04fd430c8")]),
            ),
          ),
          Ok(
            Returned(
              ToolOutput([ResultText("6ba7b811-9dad-11d1-80b4-00c04fd430c8")]),
            ),
          ),
        ))
        |> or_fail_with(
          "Expected the operation to keep the same intent after a new run and attempt change the provider call",
        )
      },
    ),
    it(
      "distinguish two intentional refunds even if amount and provider call ID coincide",
      fn() {
        // Arrange
        let operation =
          tool(
            name: "refund",
            description: "Identify the intended refund",
            input: integer_schema(),
            run: use_action,
          )
        let first = original_call()
        let previous = run_tool(operation, first, Nil, arguments: "50")
        let second =
          ToolCall(
            ..first,
            action_ref: ActionRef(namespace_dns),
            revision: ActionRevision(nil),
            attempt: AttemptId(max),
          )

        // Act
        let actual = #(
          previous,
          run_tool(operation, second, Nil, arguments: "50"),
        )

        // Assert
        actual
        |> should
        |> be_equal(#(
          Ok(
            Returned(
              ToolOutput([ResultText("6ba7b811-9dad-11d1-80b4-00c04fd430c8")]),
            ),
          ),
          Ok(
            Returned(
              ToolOutput([ResultText("6ba7b810-9dad-11d1-80b4-00c04fd430c8")]),
            ),
          ),
        ))
        |> or_fail_with(
          "Expected the operation to distinguish two intentional refunds even if amount and provider call ID coincide",
        )
      },
    ),
  ])
}

pub fn original_call() -> ToolCall {
  let actor =
    Actor(ForPerson(Principal("lee", "company", [])), [
      create_agent_ref(namespace_dns),
    ])
  ToolCall(
    RunId(nil),
    "provider-use",
    ActionRef(namespace_url),
    ActionRevision(max),
    AttemptId(nil),
    actor,
    Some(BusinessPrecondition(string("unpaid"))),
    "checkout",
  )
}

pub fn unexpected_write(
  _input: input,
  _call: ToolCall,
  _services: Receipts,
) -> Result(ToolOutput, ToolFailure) {
  panic as "A read or a rejected input reached the write handler"
}

fn context() -> LookupContext {
  let call = original_call()
  LookupContext(call.actor, call.revision, "read")
}

fn blocked() -> Tool(Receipts) {
  tool(
    name: "refund",
    description: "Record a refund",
    input: integer_schema(),
    run: unexpected_write,
  )
}

fn refusal(
  _value: Int,
  _call: ToolCall,
  failure: ToolFailure,
) -> Result(ToolOutput, ToolFailure) {
  Error(failure)
}

fn read_failure(
  _action: ActionRef,
  _context: LookupContext,
  _services: Receipts,
) -> Result(Lookup, ToolFailure) {
  Error(ToolFailure("Unavailable"))
}

fn verify_read(
  action: ActionRef,
  details: LookupContext,
  _services: Receipts,
) -> Result(Lookup, ToolFailure) {
  let expected = #(ActionRef(namespace_url), context())
  case #(action, details) == expected {
    True -> Ok(Observed([EvidenceRef(max)]))
    False -> Error(ToolFailure("Wrong lookup binding"))
  }
}

fn verify_context(
  amount: Int,
  call: ToolCall,
  expected: ToolCall,
) -> Result(ToolOutput, ToolFailure) {
  case #(amount, call) == #(50, expected) {
    True -> Ok(text_output("verified"))
    False -> Error(ToolFailure("Wrong invocation facts"))
  }
}

fn use_action(
  _amount: Int,
  call: ToolCall,
  _services: Nil,
) -> Result(ToolOutput, ToolFailure) {
  let ActionRef(id) = call.action_ref
  Ok(text_output(dream_uuid.to_string(id)))
}

fn describe_definition(value: ToolDefinition) -> #(String, String, String) {
  #(value.name, value.description, to_string(value.input))
}
