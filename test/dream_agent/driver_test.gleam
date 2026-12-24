//// A rebuilt turn can use a durable fact without reusing any local reply.

import dream_agent/driver.{
  type ModelEntry, type ModelKey, type ModelProgress, Advanced, MissingBody,
  ModelKey, ModelScope, Reconcile, RequestSettings, Settled, Started, Stopped,
  Unconfirmed, Vacant,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{Overloaded}
import dream_agent/identity.{DefinitionVersion, RunId}
import dream_agent/mock_model.{Closed, Exchange, Received, create_tool_reply}
import dream_agent/outcome.{
  BudgetNotSet, ContentRemoved, IncompatibleAnswer, InvalidStepReply,
  ModelStepMismatch, ModelStepUnavailable, OwnershipLost, ProviderFailed,
  RunChanged,
}
import dream_agent/provider.{
  type AttemptOutcome, Admission, BudgetRefused, ConsultBackoff, HighEffort,
  ModelAttempt, ModelFailed, ModelReceipt, ModelReceived, ModelRequest,
  ModelResponse, PausedByProvider, ProviderState,
}
import dream_agent/replay.{AgentDefinition}
import dream_agent/turn.{NeedModel, NeedTools, Produced, StepPosition, get_plan}
import dream_errors.{type Error}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}

import dream_uuid.{nil}
import gleam/erlang/process.{new_subject, receive_forever, send}
import gleam/json.{int}
import gleam/option.{None, Some}
import model_step_support.{
  attempt, attempt_id, initial, key, problem, receipt, settings,
}
import snippets/adapter.{capabilities}
import snippets/belongs_to_request.{belongs_to_request}
import snippets/durable_model.{durable_model}
import snippets/finish_fixture.{finish_fixture}
import snippets/scenario.{scenario}
import snippets/step_position.{step_position}

type Progress =
  Result(ModelProgress(Nil, Int, String), Error(AgentError))

pub fn tests() -> TestSuite {
  describe("Durable model step", [
    it(
      "rebind a committed response to a new turn and parse the declared output",
      fn() {
        // Act
        let actual = advanced_plan(recover(recorded()))

        // Assert
        actual
        |> should
        |> be_equal(#(attempt_id(), Ok(Produced(42))))
        |> or_fail_with(
          "Expected the operation to rebind a committed response to a new turn and parse the declared output",
        )
      },
    ),
    it("preserve the execution coordinates across reconstruction", fn() {
      // Arrange
      let assert Ok(NeedModel(original)) = get_plan(initial())
      let assert Ok(NeedModel(rebuilt)) = get_plan(initial())

      // Act
      let actual = step_position(rebuilt)

      // Assert
      actual
      |> should
      |> be_equal(step_position(original))
      |> or_fail_with(
        "Expected the operation to preserve the execution coordinates across reconstruction",
      )
    }),
    it("advance only one transition when the response requests a tool", fn() {
      // Arrange
      let response =
        create_tool_reply(
          name: "calc",
          arguments: int(42),
          call_id: "p",
          message_id: "request",
          usage: receipt().response.usage,
        )
      let result = ModelReceived([], ModelReceipt(..receipt(), response:))
      let assert Ok(Advanced(_, next)) =
        recover(Settled(key(), attempt(), result))
      let assert Ok(NeedTools(batch)) = get_plan(next)

      // Act
      let actual = step_position(batch)

      // Assert
      actual
      |> should
      |> be_equal(StepPosition("calculate", 1))
      |> or_fail_with(
        "Expected the operation to advance only one transition when the response requests a tool",
      )
    }),
    it("refuse a completed state before loading the journal", fn() {
      // Arrange
      let assert Ok(Advanced(_, next)) = recover(recorded())

      // Act
      let actual =
        durable_model(next, denied, scope: key().scope, settings: settings())

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepUnavailable)))
      |> or_fail_with(
        "Expected the operation to refuse a completed state before loading the journal",
      )
    }),
    it("reject a key for a different execution in storage", fn() {
      // Arrange
      let foreign = ModelKey(..key(), position: StepPosition("elsewhere", 0))

      // Act
      let actual = recover(Started(foreign, attempt()))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepMismatch)))
      |> or_fail_with(
        "Expected the operation to reject a key for a different execution in storage",
      )
    }),
    it("reject a key for a different logical step in storage", fn() {
      // Arrange
      let later = ModelKey(..key(), position: StepPosition("calculate", 1))

      // Act
      let actual = recover(Settled(later, attempt(), received()))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepMismatch)))
      |> or_fail_with(
        "Expected the operation to reject a key for a different logical step in storage",
      )
    }),
    it("propagate a revoked read without treating the slot as empty", fn() {
      // Act
      let actual =
        durable_model(
          initial(),
          denied,
          scope: key().scope,
          settings: settings(),
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with(
        "Expected the operation to propagate a revoked read without treating the slot as empty",
      )
    }),
    it(
      "return the original billable attempt when dispatch may have succeeded",
      fn() {
        // Act
        let actual = recover(Started(key(), attempt()))

        // Assert
        actual
        |> should
        |> be_equal(Ok(Reconcile(attempt_id())))
        |> or_fail_with(
          "Expected the operation to return the original billable attempt when dispatch may have succeeded",
        )
      },
    ),
    it("reject the pending attempt of another run", fn() {
      // Arrange
      let other =
        ModelKey(..key(), scope: ModelScope(..key().scope, run: RunId(nil)))

      // Act
      let actual = recover(Started(other, attempt()))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepMismatch)))
      |> or_fail_with(
        "Expected the operation to reject the pending attempt of another run",
      )
    }),
    it("reject a result loaded from another organization", fn() {
      // Arrange
      let other =
        ModelKey(
          ..key(),
          scope: ModelScope(..key().scope, organization: "blue"),
        )

      // Act
      let actual = recover(Settled(other, attempt(), received()))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepMismatch)))
      |> or_fail_with(
        "Expected the operation to reject a result loaded from another organization",
      )
    }),
    it("reject a result from another definition", fn() {
      // Arrange
      let assert AgentDefinition(agent, _) = key().scope.definition
      let other =
        ModelKey(
          ..key(),
          scope: ModelScope(
            ..key().scope,
            definition: AgentDefinition(agent, DefinitionVersion("v2")),
          ),
        )

      // Act
      let actual = recover(Settled(other, attempt(), received()))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepMismatch)))
      |> or_fail_with(
        "Expected the operation to reject a result from another definition",
      )
    }),
    it("reject a matching reference with changed history", fn() {
      // Arrange
      let changed =
        ModelAttempt(
          attempt_id(),
          ModelRequest(..attempt().request, messages: []),
        )

      // Act
      let actual = recover(Started(key(), changed))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepMismatch)))
      |> or_fail_with(
        "Expected the operation to reject a matching reference with changed history",
      )
    }),
    it("check generation settings against the saved request", fn() {
      // Arrange
      let changed = RequestSettings(..settings(), effort: HighEffort)

      // Act
      let actual =
        durable_model(
          initial(),
          fn(_) { Ok(recorded()) },
          scope: key().scope,
          settings: changed,
        )

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepMismatch)))
      |> or_fail_with(
        "Expected the operation to check generation settings against the saved request",
      )
    }),
    it("retain the fact that the required result was removed", fn() {
      // Act
      let actual = recover(MissingBody)

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ContentRemoved)))
      |> or_fail_with(
        "Expected the operation to retain the fact that the required result was removed",
      )
    }),
    it("reject a mismatched receipt reference", fn() {
      // Arrange
      let changed = ModelReceipt(..receipt(), reference: "other")

      // Act
      let actual =
        recover(Settled(key(), attempt(), ModelReceived([], changed)))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepMismatch)))
      |> or_fail_with(
        "Expected the operation to reject a mismatched receipt reference",
      )
    }),
    it("reject a mismatched receipt provider", fn() {
      // Arrange
      let changed = ModelReceipt(..receipt(), provider: "other")

      // Act
      let actual =
        recover(Settled(key(), attempt(), ModelReceived([], changed)))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepMismatch)))
      |> or_fail_with(
        "Expected the operation to reject a mismatched receipt provider",
      )
    }),
    it("reject a mismatched receipt model id", fn() {
      // Arrange
      let changed = ModelReceipt(..receipt(), model_id: "other")

      // Act
      let actual =
        recover(Settled(key(), attempt(), ModelReceived([], changed)))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepMismatch)))
      |> or_fail_with(
        "Expected the operation to reject a mismatched receipt model id",
      )
    }),
    it("reject a stored response handle for a different cache scope", fn() {
      // Arrange
      let state = ProviderState("dream_mock", "other", "private", ["source"])
      let response = ModelResponse(..receipt().response, state: Some(state))
      let other = ModelReceipt(..receipt(), response:)

      // Act
      let actual = recover(Settled(key(), attempt(), ModelReceived([], other)))

      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepMismatch)))
      |> or_fail_with(
        "Expected the operation to reject a stored response handle for a different cache scope",
      )
    }),
    it("reject a prior handle from a foreign provider", fn() {
      // Arrange
      let state = ProviderState("other", "test", "private", ["source"])
      let request = ModelRequest(..attempt().request, state: Some(state))

      // Act
      let actual = belongs_to_request(request, receipt())

      // Assert
      actual
      |> should
      |> be_equal(False)
      |> or_fail_with(
        "Expected the operation to reject a prior handle from a foreign provider",
      )
    }),
    it("preserve a typed refusal without a send", fn() {
      // Arrange
      let outcome = BudgetRefused(problem(BudgetNotSet))

      // Act
      let actual = recover(Settled(key(), attempt(), outcome))

      // Assert
      actual
      |> should
      |> be_equal(Ok(Stopped(attempt_id(), outcome)))
      |> or_fail_with(
        "Expected the operation to preserve a typed refusal without a send",
      )
    }),
    it("preserve a failed attempt and its original guidance", fn() {
      // Arrange
      let outcome =
        ModelFailed(
          [],
          agent_error_to_dream_error(AgentError(
            None,
            None,
            ProviderFailed("double", Overloaded),
          )),
          ConsultBackoff,
        )

      // Act
      let actual = recover(Settled(key(), attempt(), outcome))

      // Assert
      actual
      |> should
      |> be_equal(Ok(Stopped(attempt_id(), outcome)))
      |> or_fail_with(
        "Expected the operation to preserve a failed attempt and its original guidance",
      )
    }),
    it("apply the same stop checks as a standalone turn", fn() {
      // Arrange
      let response = ModelResponse(..receipt().response, stop: PausedByProvider)
      let paused = ModelReceipt(..receipt(), response:)

      // Act
      let actual = recover(Settled(key(), attempt(), ModelReceived([], paused)))

      // Assert
      actual
      |> should
      |> be_equal(
        Error(
          agent_error_to_dream_error(AgentError(
            None,
            None,
            InvalidStepReply(IncompatibleAnswer),
          )),
        ),
      )
      |> or_fail_with(
        "Expected the operation to apply the same stop checks as a standalone turn",
      )
    }),
    it("propagate loss of the provider turn before a send", fn() {
      // Act
      let actual = dispatch(Error(problem(OwnershipLost)), Ok(Nil))

      // Assert
      actual
      |> should
      |> be_equal(#(Error(problem(OwnershipLost)), [Closed([exchange()])]))
      |> or_fail_with(
        "Expected the operation to propagate loss of the provider turn before a send",
      )
    }),
    it("keep the original result private until a finish is confirmed", fn() {
      // Act
      let actual = dispatch(Ok(Nil), Error(problem(RunChanged)))

      // Assert
      actual
      |> should
      |> be_equal(
        #(Ok(Unconfirmed(attempt_id(), received(), problem(RunChanged))), [
          Received(attempt().request),
          Closed([]),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to keep the original result private until a finish is confirmed",
      )
    }),
    it(
      "send exactly once and advance only after admission and settlement",
      fn() {
        // Act
        let actual = completed_dispatch()

        // Assert
        actual
        |> should
        |> be_equal(
          #(#(attempt_id(), Ok(Produced(42))), [
            Received(attempt().request),
            Closed([]),
          ]),
        )
        |> or_fail_with(
          "Expected the operation to send exactly once and advance only after admission and settlement",
        )
      },
    ),
  ])
}

fn advanced_plan(progress: Progress) {
  let assert Ok(Advanced(id, next)) = progress
  #(id, get_plan(next))
}

fn completed_dispatch() {
  let #(result, events) = dispatch(Ok(Nil), Ok(Nil))
  #(advanced_plan(result), events)
}

fn recorded() -> ModelEntry(Nil, String) {
  Settled(key(), attempt(), received())
}

fn received() -> AttemptOutcome(String) {
  ModelReceived([], receipt())
}

fn denied(
  _key: ModelKey,
) -> Result(ModelEntry(Nil, String), Error(AgentError)) {
  Error(problem(OwnershipLost))
}

fn recover(entry: ModelEntry(Nil, String)) -> Progress {
  durable_model(
    initial(),
    fn(_) { Ok(entry) },
    scope: key().scope,
    settings: settings(),
  )
}

fn exchange() {
  Exchange(attempt().request, Ok(receipt().response))
}

fn dispatch(
  enter: Result(Nil, Error(AgentError)),
  finish: Result(Nil, Error(AgentError)),
) {
  let observed = new_subject()
  let #(script, provider) =
    scenario([exchange()], observed, fn(_) { capabilities() })
  let journal = new_subject()
  let admission =
    Admission(
      fn(candidate) {
        let assert True = candidate == attempt()
        enter
      },
      fn(candidate, _) {
        send(journal, candidate)
        Ok([])
      },
      fn(candidate, _, result) {
        let assert True = result == received()
        let assert True = candidate == receive_forever(journal)
        finish
      },
    )
  let entry = Vacant(attempt_id(), provider, admission, new_subject())
  let result = recover(entry)
  finish_fixture(script)
  let events = case receive_forever(observed) {
    Closed(_) as last -> [last]
    Received(_) as first -> [first, receive_forever(observed)]
  }
  #(result, events)
}
