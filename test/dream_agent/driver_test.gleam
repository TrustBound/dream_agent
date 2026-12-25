//// A rebuilt turn can use a durable fact without reusing any local reply.

import dream_agent/action.{AttemptId}
import dream_agent/driver.{
  type ModelEntry, type ModelKey, type ModelProgress, Advanced, MissingBody,
  ModelKey, ModelScope, Primary, Reconcile, RequestSettings, Settled, Started,
  Stopped, Switched, Unconfirmed, Vacant,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{Overloaded}
import dream_agent/identity.{DefinitionVersion, RunId}
import dream_agent/limit.{TurnLimit, apply_limits, create_limits, set_max_turns}
import dream_agent/message.{Succeeded, ToolResult, UserMessage, UserText}
import dream_agent/mock_model.{Closed, Exchange, Received, create_tool_reply}
import dream_agent/outcome.{
  AttemptConflict, BudgetNotSet, ContentRemoved, IncompatibleAnswer,
  InvalidStepReply, LimitReached, ModelStepMismatch, ModelStepUnavailable,
  ModelTaskFailed, ModelTaskInterrupted, OwnershipLost, ProviderFailed,
  RunChanged,
}
import dream_agent/provider.{
  type AttemptOutcome, Admission, BudgetRefused, ConsultBackoff, HighEffort,
  Model, ModelAttempt, ModelFailed, ModelOptions, ModelReceipt, ModelReceived,
  ModelRequest, ModelResponse, PausedByProvider, ProviderState, create_settings,
  provider,
}
import dream_agent/replay.{AgentDefinition}
import dream_agent/turn.{
  NeedModel, NeedTools, Produced, StepPosition, ToolBatchResult, apply_reply,
  create_reply, get_plan, get_request_input, get_request_position,
}
import dream_errors.{type Error}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import snippets/managed_step.{managed_step}
import snippets/managed_task.{managed_task}

import dream_uuid.{nil}
import gleam/erlang/process.{
  type Pid, type Subject, ProcessDown, is_alive, kill, monitor, named_subject,
  new_name, new_selector, new_subject, receive_forever, select_specific_monitor,
  selector_receive_forever, self, send, spawn_unlinked, trap_exits,
}
import gleam/function.{identity}
import gleam/json.{int}
import gleam/option.{None, Some}
import model_step_support.{
  attempt, attempt_id, initial, key, problem, receipt, settings,
}
import snippets/adapter.{capabilities}
import snippets/belongs_to_request.{belongs_to_request}
import snippets/durable_model.{durable_model}
import snippets/finish_fixture.{finish_fixture}
import snippets/model_task.{drive_task, interrupt_task}
import snippets/scenario.{scenario}
import snippets/step_position.{step_position}

type Progress =
  Result(ModelProgress(Nil, Int, String), Error(AgentError))

pub fn tests() -> TestSuite {
  describe("Durable model step", [
    it(
      "recover the switched response with the original typed output reader",
      fn() {
        // Arrange
        let result = ModelReceived([], alternate_receipt())
        // Act
        let actual = advanced_plan(replay_switch(replacement(), Some(result)))
        // Assert
        actual
        |> should
        |> be_equal(#(replacement().id, Ok(Produced(42))))
        |> or_fail_with(
          "Expected to recover the switched response with the original typed output reader",
        )
      },
    ),
    it("reconcile a switched attempt without resending", fn() {
      // Arrange
      let next = replacement()
      // Act
      let actual = replay_switch(next, None)
      // Assert
      actual
      |> should
      |> be_equal(Ok(Reconcile(next.id)))
      |> or_fail_with(
        "Expected to reconcile a switched attempt without resending",
      )
    }),
    it("retain a failed destination under its own attempt identity", fn() {
      // Arrange
      let failure = ModelFailed([], problem(OwnershipLost), ConsultBackoff)
      // Act
      let actual = replay_switch(replacement(), Some(failure))
      // Assert
      actual
      |> should
      |> be_equal(Ok(Stopped(replacement().id, failure)))
      |> or_fail_with(
        "Expected to retain a failed destination under its own attempt identity",
      )
    }),
    it("reject an original receipt presented as the fallback response", fn() {
      // Arrange
      let result = received()
      // Act
      let actual = replay_switch(replacement(), Some(result))
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepMismatch)))
      |> or_fail_with(
        "Expected to reject an original receipt presented as the fallback response",
      )
    }),
    it("reject a switched record with a reused attempt identity", fn() {
      // Arrange
      let next = ModelAttempt(..replacement(), id: attempt_id())
      // Act
      let actual = replay_switch(next, None)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(AttemptConflict)))
      |> or_fail_with(
        "Expected to reject a switched record with a reused attempt identity",
      )
    }),
    it("refuse an inherited server continuation on fallback recovery", fn() {
      // Arrange
      let request =
        ModelRequest(
          ..replacement().request,
          state: Some(ProviderState("old", "private", "old", [])),
        )
      // Act
      let actual = replay_switch(ModelAttempt(..replacement(), request:), None)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepMismatch)))
      |> or_fail_with(
        "Expected to refuse an inherited server continuation on fallback recovery",
      )
    }),
    it("refuse a changed output contract on fallback recovery", fn() {
      // Arrange
      let request = ModelRequest(..replacement().request, output: None)
      // Act
      let actual = replay_switch(ModelAttempt(..replacement(), request:), None)
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepMismatch)))
      |> or_fail_with(
        "Expected to refuse a changed output contract on fallback recovery",
      )
    }),
    it("refuse a switch recorded for another position", fn() {
      // Arrange
      let wrong = ModelKey(..key(), position: StepPosition("other", 0))
      let entry = Switched(wrong, attempt(), replacement(), None)
      // Act
      let actual =
        managed_step(
          initial(),
          fn(_) { Ok(entry) },
          key().scope,
          settings(),
          shape(1),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelStepMismatch)))
      |> or_fail_with(
        "Expected to refuse a switch recorded for another position",
      )
    }),
    it("keep only destination history after a switched tool exchange", fn() {
      // Arrange
      let state = after_batch()
      let #(_, next) = next_attempt(state)
      let assert [first, _, _] = next.request.messages
      // Act
      let actual = #(next.request.model, first)
      // Assert
      actual
      |> should
      |> be_equal(#(
        replacement().request.model,
        UserMessage([UserText("approved")]),
      ))
      |> or_fail_with(
        "Expected to keep only destination history after a switched tool exchange",
      )
    }),
    it("stop before gate admission at the resolved turn allowance", fn() {
      // Arrange
      let state = after_batch()
      let entry = Primary(gate_probe())
      // Act
      let actual =
        managed_step(
          state,
          fn(_) { Ok(entry) },
          key().scope,
          settings(),
          shape(1),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(LimitReached(TurnLimit(1)))))
      |> or_fail_with(
        "Expected to stop before gate admission at the resolved turn allowance",
      )
    }),
    it("reach the gate after a tool batch when another turn is available", fn() {
      // Arrange
      let state = after_batch()
      let entry = Primary(gate_probe())
      // Act
      let actual =
        managed_step(
          state,
          fn(_) { Ok(entry) },
          key().scope,
          settings(),
          shape(2),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with(
        "Expected to reach the gate after a tool batch when another turn is available",
      )
    }),
    it("reconcile a started primary attempt even at the turn allowance", fn() {
      // Arrange
      let state = after_batch()
      let #(position, next) = next_attempt(state)
      let entry = Primary(Started(position, next))
      // Act
      let actual =
        managed_step(
          state,
          fn(_) { Ok(entry) },
          key().scope,
          settings(),
          shape(1),
        )
      // Assert
      actual
      |> should
      |> be_equal(Ok(Reconcile(next.id)))
      |> or_fail_with(
        "Expected to reconcile a started primary attempt even at the turn allowance",
      )
    }),
    it("restore a recorded primary reply through the managed driver", fn() {
      // Arrange
      let entry = Primary(recorded())
      // Act
      let actual =
        advanced_plan(managed_step(
          initial(),
          fn(_) { Ok(entry) },
          key().scope,
          settings(),
          shape(1),
        ))
      // Assert
      actual
      |> should
      |> be_equal(#(attempt_id(), Ok(Produced(42))))
      |> or_fail_with(
        "Expected to restore a recorded primary reply through the managed driver",
      )
    }),
    it("recover the destination receipt in a monitored managed worker", fn() {
      // Arrange
      let entry =
        Switched(
          key(),
          attempt(),
          replacement(),
          Some(ModelReceived([], alternate_receipt())),
        )
      // Act
      let actual =
        advanced_plan(managed_task(
          initial(),
          fn(_) { Ok(entry) },
          new_subject(),
          key().scope,
          settings(),
          shape(1),
        ))
      // Assert
      actual
      |> should
      |> be_equal(#(replacement().id, Ok(Produced(42))))
      |> or_fail_with(
        "Expected to recover the destination receipt in a monitored managed worker",
      )
    }),
    it("apply the same turn allowance inside a monitored worker", fn() {
      // Arrange
      let state = after_batch()
      let entry = Primary(gate_probe())
      // Act
      let actual =
        managed_task(
          state,
          fn(_) { Ok(entry) },
          new_subject(),
          key().scope,
          settings(),
          shape(1),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(LimitReached(TurnLimit(1)))))
      |> or_fail_with(
        "Expected to apply the same turn allowance inside a monitored worker",
      )
    }),

    it("advance a committed model step in an interruptible worker", fn() {
      // Arrange
      let started = new_subject()
      // Act
      let actual =
        advanced_plan(drive_task(
          initial(),
          fn(_) { Ok(recorded()) },
          started,
          scope: key().scope,
          settings: settings(),
        ))
      // Assert
      actual
      |> should
      |> be_equal(#(attempt_id(), Ok(Produced(42))))
      |> or_fail_with("Expected to advance the recorded response in the worker")
    }),
    it("return the original journal refusal through the worker", fn() {
      // Arrange
      let started = new_subject()
      // Act
      let actual =
        drive_task(
          initial(),
          denied,
          started,
          scope: key().scope,
          settings: settings(),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(OwnershipLost)))
      |> or_fail_with("Expected to retain the journal refusal")
    }),
    it("redact a crashing model task without exposing private inputs", fn() {
      // Arrange
      let started = new_subject()
      // Act
      let actual =
        drive_task(
          initial(),
          crash_loader,
          started,
          scope: key().scope,
          settings: settings(),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelTaskFailed)))
      |> or_fail_with("Expected a safe model task failure")
    }),
    it("withhold execution when the private task receiver is unavailable", fn() {
      // Arrange
      let started = named_subject(new_name("missing_model_task"))
      // Act
      let actual =
        drive_task(
          initial(),
          denied,
          started,
          scope: key().scope,
          settings: settings(),
        )
      // Assert
      actual
      |> should
      |> be_equal(Error(problem(ModelTaskFailed)))
      |> or_fail_with(
        "Expected a missing receiver to prevent the journal lookup",
      )
    }),
    it(
      "interrupt an exit trapping provider and observe its death before returning",
      fn() {
        // Arrange
        let #(_, task, worker, finished) = blocked_task()
        // Act
        let actual = stop_provider(task, worker, finished)
        // Assert
        actual
        |> should
        |> be_equal(#(Error(problem(ModelTaskInterrupted)), False))
        |> or_fail_with(
          "Expected a stopped provider before the interruption result",
        )
      },
    ),
    it("stop an exit trapping model worker when its caller disappears", fn() {
      // Arrange
      let #(owner, _, worker, _) = blocked_task()
      // Act
      let actual = lose_owner(owner, worker)
      // Assert
      actual
      |> should
      |> be_equal(False)
      |> or_fail_with("Expected caller loss to stop the provider")
    }),
    it(
      "keep a replacement step independent of the original stop capability",
      fn() {
        // Arrange
        let #(_, old, _, first) = blocked_task()
        interrupt_task(old)
        let assert Error(_) = receive_forever(first)
        let #(_, next, worker, second) = blocked_task()
        // Act
        let actual = stop_replacement(old, next, worker, second)
        // Assert
        actual
        |> should
        |> be_equal(#(True, Error(problem(ModelTaskInterrupted))))
        |> or_fail_with(
          "Expected each stop capability to address its original task",
        )
      },
    ),
    it("reconcile a started attempt after interruption during settlement", fn() {
      // Arrange
      let started = new_subject()
      let settling = new_subject()
      let finished = new_subject()
      let _owner =
        spawn_unlinked(fn() {
          let result =
            drive_task(
              initial(),
              fn(_) { Ok(settling_entry(settling)) },
              started,
              scope: key().scope,
              settings: settings(),
            )
          send(finished, result)
        })
      let task = receive_forever(started)
      let dispatch = receive_forever(settling)
      // Act
      let actual = recover_interruption(task, finished, dispatch)
      // Assert
      actual
      |> should
      |> be_equal(#(
        Error(problem(ModelTaskInterrupted)),
        Ok(Reconcile(attempt_id())),
      ))
      |> or_fail_with(
        "Expected to reconcile the original dispatch after interrupted settlement",
      )
    }),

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
    it(
      "preserve tool work across local, explicit and worker-driven steps",
      fn() {
        // Arrange
        let response =
          create_tool_reply(
            name: "calc",
            arguments: int(42),
            call_id: "p",
            message_id: "request",
            usage: receipt().response.usage,
          )
        let entry =
          Primary(Settled(
            key(),
            attempt(),
            ModelReceived([], ModelReceipt(..receipt(), response:)),
          ))
        let state = initial()
        let assert Ok(NeedModel(request)) = get_plan(state)
        let assert Ok(local) =
          apply_reply(state, create_reply(request, result: Ok(response)))
        // Act
        let assert Ok(Advanced(manual_id, manual)) =
          managed_step(
            initial(),
            fn(_) { Ok(entry) },
            key().scope,
            settings(),
            shape(1),
          )
        let assert Ok(Advanced(worker_id, worker)) =
          managed_task(
            initial(),
            fn(_) { Ok(entry) },
            new_subject(),
            key().scope,
            settings(),
            shape(1),
          )
        let actual = #(
          #(manual_id, tool_trace(manual)),
          #(worker_id, tool_trace(worker)),
        )
        // Assert
        actual
        |> should
        |> be_equal(#(
          #(attempt_id(), tool_trace(local)),
          #(attempt_id(), tool_trace(local)),
        ))
        |> or_fail_with(
          "Every driver should expose the same next tool call at the same position",
        )
      },
    ),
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

fn crash_loader(
  _key: ModelKey,
) -> Result(ModelEntry(Nil, String), Error(AgentError)) {
  panic as "private provider input"
}

fn blocked_task() {
  let started = new_subject()
  let running = new_subject()
  let finished = new_subject()
  let owner =
    spawn_unlinked(fn() {
      let result =
        drive_task(
          initial(),
          fn(_) { Ok(blocked_entry(running)) },
          started,
          scope: key().scope,
          settings: settings(),
        )
      send(finished, result)
    })
  let task = receive_forever(started)
  let worker = receive_forever(running)
  #(owner, task, worker, finished)
}

fn blocked_entry(running: Subject(Pid)) -> ModelEntry(Nil, String) {
  let model =
    provider(
      name: "dream_mock",
      settings: create_settings(),
      send: fn(_, _, _) {
        trap_exits(True)
        send(running, self())
        receive_forever(new_subject())
      },
      describe: fn(_) { capabilities() },
    )
  let admission =
    Admission(fn(_) { Ok(Nil) }, fn(_, _) { Ok([]) }, fn(_, _, _) {
      panic as "interruption must not invent a receipt"
    })
  Vacant(attempt_id(), model, admission, new_subject())
}

fn stop_provider(task, worker, finished) {
  interrupt_task(task)
  let progress = receive_forever(finished)
  #(progress, is_alive(worker))
}

fn lose_owner(owner, worker) {
  let selector =
    new_selector() |> select_specific_monitor(monitor(worker), identity)
  kill(owner)
  let assert ProcessDown(_, _, _) = selector_receive_forever(selector)
  is_alive(worker)
}

fn stop_replacement(old, next, worker, finished) {
  interrupt_task(old)
  let active = is_alive(worker)
  interrupt_task(next)
  #(active, receive_forever(finished))
}

fn settling_entry(settling) -> ModelEntry(Nil, String) {
  let model =
    provider(
      name: "dream_mock",
      settings: create_settings(),
      send: fn(_, _, _) { Ok(receipt().response) },
      describe: fn(_) { capabilities() },
    )
  let admission =
    Admission(fn(_) { Ok(Nil) }, fn(_, _) { Ok([]) }, fn(dispatch, _, _) {
      send(settling, dispatch)
      receive_forever(new_subject())
    })
  Vacant(attempt_id(), model, admission, new_subject())
}

fn recover_interruption(task, finished, dispatch) {
  interrupt_task(task)
  let progress = receive_forever(finished)
  #(progress, recover(Started(key(), dispatch)))
}

fn shape(turns) {
  create_limits()
  |> set_max_turns(turns)
  |> apply_limits(create_limits() |> set_max_turns(20))
}

fn replacement() {
  let previous = attempt().request
  let model = Model("alternate", "second", ModelOptions([]))
  let request =
    ModelRequest(
      ..previous,
      reference: "other",
      model:,
      messages: [UserMessage([UserText("approved")])],
      effort: HighEffort,
    )
  ModelAttempt(AttemptId(nil), request)
}

fn alternate_receipt() {
  ModelReceipt(
    ..receipt(),
    reference: "other",
    provider: "alternate",
    model_id: "second",
  )
}

fn replay_switch(destination, outcome) -> Progress {
  let entry = Switched(key(), attempt(), destination, outcome)
  managed_step(
    initial(),
    fn(_) { Ok(entry) },
    key().scope,
    settings(),
    shape(1),
  )
}

fn after_batch() {
  let response =
    create_tool_reply(
      name: "calc",
      arguments: int(42),
      call_id: "p",
      message_id: "request",
      usage: receipt().response.usage,
    )
  let outcome =
    ModelReceived([], ModelReceipt(..alternate_receipt(), response:))
  let assert Ok(Advanced(_, next)) = replay_switch(replacement(), Some(outcome))
  let assert Ok(NeedTools(batch)) = get_plan(next)
  let result = ToolResult("p", "calc", [], Succeeded)
  let assert Ok(state) =
    apply_reply(
      next,
      create_reply(batch, result: Ok(ToolBatchResult([result]))),
    )
  state
}

fn next_attempt(state) {
  let assert Ok(NeedModel(step)) = get_plan(state)
  let work = get_request_input(step)
  let request =
    ModelRequest(
      ..attempt().request,
      model: work.model,
      messages: work.messages,
    )
  #(
    ModelKey(key().scope, get_request_position(step)),
    ModelAttempt(attempt_id(), request),
  )
}

fn gate_probe() -> ModelEntry(Nil, String) {
  let model =
    provider(
      name: "alternate",
      settings: create_settings(),
      send: fn(_, _, _) { panic as "A refused turn cannot send" },
      describe: fn(_) { capabilities() },
    )
  let admission =
    Admission(
      fn(_) { Error(problem(OwnershipLost)) },
      fn(_, _) { panic as "Unexpected budget charge" },
      fn(_, _, _) { panic as "Unexpected settlement" },
    )
  Vacant(attempt_id(), model, admission, new_subject())
}

fn tool_trace(state) {
  let assert Ok(NeedTools(batch)) = get_plan(state)
  #(step_position(batch), get_request_input(batch))
}
