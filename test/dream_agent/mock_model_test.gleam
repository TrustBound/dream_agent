//// Exercise a scripted provider through the ordinary request boundary.

import dream_agent/error.{AgentError}
import dream_agent/failure.{
  Overloaded, ProviderMismatch, ScriptExhausted, ScriptStopped,
  UnexpectedRequest,
}
import dream_agent/history.{get_messages}
import dream_agent/history_test.{allowed_messages, shared_history}
import dream_agent/message.{AssistantText, ToolUse, UserMessage, UserText}
import dream_agent/mock_model.{
  Closed, Exchange, Received, create_mock_model, create_mock_provider,
}
import dream_agent/outcome.{ProviderFailed}
import dream_agent/provider.{
  type Capabilities, type ModelRequest, Capabilities, EndOfTurn, MediumEffort,
  Model, ModelOptions, ModelReceipt, ModelRequest, ModelResponse, NoCache,
  ServerContext, StableInstructions, ToolDefinition, ToolUseRequested,
  get_capabilities, run_request,
}
import dream_agent/usage.{type Usage, Usage}
import dream_errors.{Failed, Invalid, Unavailable}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import gleam/erlang/process.{new_subject, receive_forever, spawn}
import gleam/json.{object, string}
import gleam/option.{None}
import snippets/final_exchange.{final_exchange}
import snippets/finish_fixture.{finish_fixture}
import snippets/scenario.{scenario}
import snippets/scripted_model.{scripted_model}
import snippets/tool_exchange.{tool_exchange}

pub fn tests() -> TestSuite {
  describe("Scripted provider", [
    it("send only permitted history to the adapter after adding a reader", fn() {
      // Arrange
      let assert Ok(view) = shared_history()
      let input = request("audience")
      let expected = ModelRequest(..input, messages: allowed_messages())
      let observed = new_subject()
      let #(script, provider) =
        scenario([final_exchange(expected, counts())], observed, capabilities)
      let assert Ok(_) =
        run_request(
          ModelRequest(..input, messages: get_messages(view)),
          provider,
          events: new_subject(),
        )
      finish_fixture(script)

      // Act
      let actual = receive_forever(observed)

      // Assert
      actual
      |> should
      |> be_equal(Received(expected))
      |> or_fail_with(
        "Expected the operation to send only permitted history to the adapter after adding a reader",
      )
    }),
    it("report unconsumed exchanges when the owner exits normally", fn() {
      // Arrange
      let observed = new_subject()
      let remaining = final_exchange(request("first"), counts())
      let _owner = spawn(fn() { scenario([remaining], observed, capabilities) })

      // Act
      let actual = receive_forever(observed)

      // Assert
      actual
      |> should
      |> be_equal(Closed([remaining]))
      |> or_fail_with(
        "Expected the operation to report unconsumed exchanges when the owner exits normally",
      )
    }),
    it("signal that a fully consumed script closed cleanly", fn() {
      // Arrange
      let first = request("first")
      let observed = new_subject()
      let #(script, provider) =
        scenario([final_exchange(first, counts())], observed, capabilities)
      let assert Ok(_) = run_request(first, provider, events: new_subject())
      let assert Received(_) = receive_forever(observed)
      finish_fixture(script)

      // Act
      let actual = receive_forever(observed)

      // Assert
      actual
      |> should
      |> be_equal(Closed([]))
      |> or_fail_with(
        "Expected the operation to signal that a fully consumed script closed cleanly",
      )
    }),
    it("route a local model without changing its options", fn() {
      // Arrange
      let options = ModelOptions([#("format", string("plain"))])

      // Act
      let actual = create_mock_model(id: "custom", options: options)

      // Assert
      actual
      |> should
      |> be_equal(Model("dream_mock", "custom", options))
      |> or_fail_with(
        "Expected the operation to route a local model without changing its options",
      )
    }),
    it("read the capabilities supplied by the test", fn() {
      // Arrange
      let first = request("first")
      let observed = new_subject()
      let #(_script, provider) =
        scenario([final_exchange(first, counts())], observed, capabilities)

      // Act
      let actual = get_capabilities(provider, "orders")

      // Assert
      actual
      |> should
      |> be_equal(Capabilities(4000, True, False, True, False, True))
      |> or_fail_with(
        "Expected the operation to read the capabilities supplied by the test",
      )
    }),
    it(
      "return the scripted text and exact usage through the normal provider boundary",
      fn() {
        // Arrange
        let first = request("first")
        let observed = new_subject()
        let #(_script, provider) =
          scenario([final_exchange(first, counts())], observed, capabilities)

        // Act
        let actual = run_request(first, provider, events: new_subject())

        // Assert
        actual
        |> should
        |> be_equal(
          Ok(ModelReceipt(
            "first",
            "dream_mock",
            "orders",
            ModelResponse(
              "answer",
              [AssistantText("Order shipped.")],
              EndOfTurn,
              counts(),
              None,
              None,
            ),
          )),
        )
        |> or_fail_with(
          "Expected the operation to return the scripted text and exact usage through the normal provider boundary",
        )
      },
    ),
    it("emit the full request to the private observer", fn() {
      // Arrange
      let first = request("first")
      let observed = new_subject()
      let #(_script, provider) =
        scenario([final_exchange(first, counts())], observed, capabilities)
      let assert Ok(_) = run_request(first, provider, events: new_subject())

      // Act
      let actual = receive_forever(observed)

      // Assert
      actual
      |> should
      |> be_equal(Received(first))
      |> or_fail_with(
        "Expected the operation to emit the full request to the private observer",
      )
    }),
    it("return a typed failure for an empty script", fn() {
      // Arrange
      let first = request("first")
      let observed = new_subject()
      let #(_script, provider) = scenario([], observed, capabilities)

      // Act
      let actual = run_request(first, provider, events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Model script exhausted",
          AgentError(None, None, ProviderFailed("first", ScriptExhausted)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to return a typed failure for an empty script",
      )
    }),
    it("exhaust the script after its final answer", fn() {
      // Arrange
      let first = request("first")
      let observed = new_subject()
      let #(_script, provider) =
        scenario([final_exchange(first, counts())], observed, capabilities)
      let previous = run_request(first, provider, events: new_subject())

      // Act
      let actual = #(
        previous,
        run_request(first, provider, events: new_subject()),
      )

      // Assert
      actual
      |> should
      |> be_equal(#(
        Ok(ModelReceipt(
          "first",
          "dream_mock",
          "orders",
          ModelResponse(
            "answer",
            [AssistantText("Order shipped.")],
            EndOfTurn,
            counts(),
            None,
            None,
          ),
        )),
        Error(Failed(
          "Model script exhausted",
          AgentError(None, None, ProviderFailed("first", ScriptExhausted)),
        )),
      ))
      |> or_fail_with(
        "Expected the operation to exhaust the script after its final answer",
      )
    }),
    it("report a stopped script without waiting for a provider reply", fn() {
      // Arrange
      let first = request("first")
      let observed = new_subject()
      let #(script, provider) =
        scenario([final_exchange(first, counts())], observed, capabilities)
      finish_fixture(script)

      // Act
      let actual = run_request(first, provider, events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Unavailable(
          "Model script stopped",
          AgentError(None, None, ProviderFailed("first", ScriptStopped)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to report a stopped script without waiting for a provider reply",
      )
    }),
    it("deliver a proposal without invoking a tool", fn() {
      // Arrange
      let first = request("first")
      let observed = new_subject()
      let arguments = object([#("order", string("1182"))])
      let #(_script, provider) =
        scenario(
          [tool_exchange(first, arguments, counts())],
          observed,
          capabilities,
        )

      // Act
      let actual = run_request(first, provider, events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(ModelReceipt(
          "first",
          "dream_mock",
          "orders",
          ModelResponse(
            "proposal",
            [ToolUse("call", "lookup", arguments)],
            ToolUseRequested,
            counts(),
            None,
            None,
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to deliver a proposal without invoking a tool",
      )
    }),
    it(
      "consume a scripted provider failure and share progress across adapters",
      fn() {
        // Arrange
        let first = request("first")
        let observed = new_subject()
        let second = request("second")
        let #(script, provider) =
          scenario(
            [
              Exchange(first, Error(Overloaded)),
              final_exchange(second, counts()),
            ],
            observed,
            capabilities,
          )
        let previous = run_request(first, provider, events: new_subject())
        let later = create_mock_provider(script, describe: capabilities)

        // Act
        let actual = #(
          previous,
          run_request(second, later, events: new_subject()),
        )

        // Assert
        actual
        |> should
        |> be_equal(#(
          Error(Unavailable(
            "Provider unavailable",
            AgentError(None, None, ProviderFailed("first", Overloaded)),
          )),
          Ok(ModelReceipt(
            "second",
            "dream_mock",
            "orders",
            ModelResponse(
              "answer",
              [AssistantText("Order shipped.")],
              EndOfTurn,
              counts(),
              None,
              None,
            ),
          )),
        ))
        |> or_fail_with(
          "Expected the operation to consume a scripted provider failure and share progress across adapters",
        )
      },
    ),
    it(
      "observe requests that return scripted failures and successes in order",
      fn() {
        // Arrange
        let first = request("first")
        let observed = new_subject()
        let second = request("second")
        let #(script, provider) =
          scenario(
            [
              Exchange(first, Error(Overloaded)),
              final_exchange(second, counts()),
            ],
            observed,
            capabilities,
          )
        let assert Error(_) =
          run_request(first, provider, events: new_subject())
        let later = create_mock_provider(script, describe: capabilities)
        let assert Ok(_) = run_request(second, later, events: new_subject())

        // Act
        let actual = #(receive_forever(observed), receive_forever(observed))

        // Assert
        actual
        |> should
        |> be_equal(#(Received(first), Received(second)))
        |> or_fail_with(
          "Expected the operation to observe requests that return scripted failures and successes in order",
        )
      },
    ),
    it("check the complete request including messages", fn() {
      // Arrange
      let first = request("first")
      let observed = new_subject()
      let #(_script, provider) =
        scenario([final_exchange(first, counts())], observed, capabilities)
      let changed =
        ModelRequest(..first, messages: [UserMessage([UserText("private")])])

      // Act
      let actual = run_request(changed, provider, events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Unexpected scripted request",
          AgentError(
            None,
            None,
            ProviderFailed("first", UnexpectedRequest("first")),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to check the complete request including messages",
      )
    }),
    it("check the complete request including tools", fn() {
      // Arrange
      let first = request("first")
      let observed = new_subject()
      let #(_script, provider) =
        scenario([final_exchange(first, counts())], observed, capabilities)
      let changed = ModelRequest(..first, tools: [])

      // Act
      let actual = run_request(changed, provider, events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Unexpected scripted request",
          AgentError(
            None,
            None,
            ProviderFailed("first", UnexpectedRequest("first")),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to check the complete request including tools",
      )
    }),
    it("check the complete request including settings", fn() {
      // Arrange
      let first = request("first")
      let observed = new_subject()
      let #(_script, provider) =
        scenario([final_exchange(first, counts())], observed, capabilities)
      let changed = ModelRequest(..first, cache_key: "other")

      // Act
      let actual = run_request(changed, provider, events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Unexpected scripted request",
          AgentError(
            None,
            None,
            ProviderFailed("first", UnexpectedRequest("first")),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to check the complete request including settings",
      )
    }),
    it("check the complete request including model", fn() {
      // Arrange
      let first = request("first")
      let observed = new_subject()
      let #(_script, provider) =
        scenario([final_exchange(first, counts())], observed, capabilities)
      let changed =
        ModelRequest(
          ..first,
          model: create_mock_model(id: "other", options: ModelOptions([])),
        )

      // Act
      let actual = run_request(changed, provider, events: new_subject())

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Unexpected scripted request",
          AgentError(
            None,
            None,
            ProviderFailed("first", UnexpectedRequest("first")),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to check the complete request including model",
      )
    }),
    it("keep an expected exchange pending after an out of order request", fn() {
      // Arrange
      let first = request("first")
      let observed = new_subject()
      let #(_script, provider) =
        scenario([final_exchange(first, counts())], observed, capabilities)
      let previous =
        run_request(request("second"), provider, events: new_subject())

      // Act
      let actual = #(
        previous,
        run_request(first, provider, events: new_subject()),
      )

      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Invalid(
          "Unexpected scripted request",
          AgentError(
            None,
            None,
            ProviderFailed("second", UnexpectedRequest("first")),
          ),
        )),
        Ok(ModelReceipt(
          "first",
          "dream_mock",
          "orders",
          ModelResponse(
            "answer",
            [AssistantText("Order shipped.")],
            EndOfTurn,
            counts(),
            None,
            None,
          ),
        )),
      ))
      |> or_fail_with(
        "Expected the operation to keep an expected exchange pending after an out of order request",
      )
    }),
    it("observe the actual unexpected request for diagnosis", fn() {
      // Arrange
      let first = request("first")
      let observed = new_subject()
      let #(_script, provider) =
        scenario([final_exchange(first, counts())], observed, capabilities)
      let other = request("another")
      let assert Error(_) = run_request(other, provider, events: new_subject())

      // Act
      let actual = receive_forever(observed)

      // Assert
      actual
      |> should
      |> be_equal(Received(other))
      |> or_fail_with(
        "Expected the operation to observe the actual unexpected request for diagnosis",
      )
    }),
    it("keep independent scripts isolated for the same expected request", fn() {
      // Arrange
      let first = request("first")
      let observed = new_subject()
      let #(_script, provider) =
        scenario([final_exchange(first, counts())], observed, capabilities)
      let #(_second, other) =
        scenario(
          [Exchange(first, Error(Overloaded))],
          new_subject(),
          capabilities,
        )
      let previous = run_request(first, other, events: new_subject())

      // Act
      let actual = #(
        previous,
        run_request(first, provider, events: new_subject()),
      )

      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Unavailable(
          "Provider unavailable",
          AgentError(None, None, ProviderFailed("first", Overloaded)),
        )),
        Ok(ModelReceipt(
          "first",
          "dream_mock",
          "orders",
          ModelResponse(
            "answer",
            [AssistantText("Order shipped.")],
            EndOfTurn,
            counts(),
            None,
            None,
          ),
        )),
      ))
      |> or_fail_with(
        "Expected the operation to keep independent scripts isolated for the same expected request",
      )
    }),
    it("reject a different provider before advancing the local script", fn() {
      // Arrange
      let first = request("first")
      let observed = new_subject()
      let #(_script, provider) =
        scenario([final_exchange(first, counts())], observed, capabilities)
      let other =
        ModelRequest(
          ..first,
          model: Model("remote", "orders", ModelOptions([])),
        )
      let previous = run_request(other, provider, events: new_subject())

      // Act
      let actual = #(
        previous,
        run_request(first, provider, events: new_subject()),
      )

      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(Invalid(
          "Provider or context mismatch",
          AgentError(None, None, ProviderFailed("first", ProviderMismatch)),
        )),
        Ok(ModelReceipt(
          "first",
          "dream_mock",
          "orders",
          ModelResponse(
            "answer",
            [AssistantText("Order shipped.")],
            EndOfTurn,
            counts(),
            None,
            None,
          ),
        )),
      ))
      |> or_fail_with(
        "Expected the operation to reject a different provider before advancing the local script",
      )
    }),
  ])
}

fn request(reference: String) -> ModelRequest {
  ModelRequest(
    reference: reference,
    model: scripted_model(),
    instructions: [StableInstructions("Reply to the order question")],
    tools: [ToolDefinition("lookup", "Check an order", object([]))],
    messages: [UserMessage([UserText("Order status?")])],
    output: None,
    effort: MediumEffort,
    max_output_tokens: 50,
    cache: NoCache,
    context: ServerContext(False, False),
    state: None,
    cache_key: "lab",
  )
}

fn capabilities(id: String) -> Capabilities {
  Capabilities(4000, True, False, True, False, id == "orders")
}

fn counts() -> Usage {
  Usage(1, 2, 3, 4, 1, 1)
}
