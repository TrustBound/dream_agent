//// Check every admission and completion through the public adapter boundary.

import dream_agent/action.{type AttemptId, AttemptId}
import dream_agent/anthropic_test.{request}
import dream_agent/config.{add_provider, create_config, validate_config}
import dream_agent/driver.{
  FallbackStore, MissingBody, ModelKey, ModelScope, Settled, Started,
}
import dream_agent/error.{
  type AgentError, AgentError, agent_error_to_dream_error,
}
import dream_agent/failure.{
  ConnectionFailed, CredentialsRejected, InvalidRequest, Overloaded,
  ProviderMismatch, RateLimited, RequestRejected, ResponseFailed,
  SpendCapReached, StateMismatch, StreamBroken, StreamRejected,
  UnsupportedModelOptions,
}
import dream_agent/history_test.{
  allowed_messages, fallback_journal, read_for_audience,
}
import dream_agent/limit.{ReportedSpend, Reservation}
import dream_agent/message.{UserMessage, UserText}
import dream_agent/mock_model.{
  type Exchange, type ScriptEvent, Closed, Exchange, Received, create_text_reply,
}
import dream_agent/outcome.{
  AttemptConflict, BudgetNotSet, ContentRemoved, ExposureUnbounded,
  ModelStepMismatch, ModelStepUnavailable, OwnershipLost, ProviderFailed,
  RunChanged, UnknownProvider,
}
import dream_agent/provider.{
  type Admission, type AttemptOutcome, type AttemptResult, type BudgetEntry,
  type ModelAttempt, type ModelRequest, Admission, BudgetEntry, BudgetRefused,
  ConsultBackoff, ConsultGate, HighEffort, ModelAttempt, ModelFailed,
  ModelReceipt, ModelReceived, ModelRequest, ModelResponse, NoGuidance,
  NotAdmitted, ProviderState, RateCounter, RateObservation, Recorded, Terminal,
  Unreconciled,
}
import dream_agent/usage.{Usage}
import dream_errors.{type Error}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import dream_uuid.{namespace_url, nil}
import gleam/erlang/process.{type Subject, new_subject, receive_forever, send}
import gleam/list.{map, reverse}
import gleam/option.{None, Some}
import gleam/time/timestamp.{from_unix_seconds}
import model_step_support.{key}
import script_support.{load_script_events}
import snippets/adapter.{capabilities}
import snippets/admitted_request.{admitted_request}
import snippets/fallback_dispatch.{fallback_dispatch}
import snippets/finish_fixture.{finish_fixture}
import snippets/scenario.{scenario}
import snippets/scripted_model.{scripted_model}
import snippets/selected_fallback.{selected_fallback}

type Step {
  Entered(ModelAttempt)
  Checked(ModelAttempt, AttemptId)
  Finished(ModelAttempt, AttemptId, AttemptOutcome(String))
  End
}

type Observation {
  Observation(
    results: List(AttemptResult(String)),
    steps: List(Step),
    provider: List(ScriptEvent),
  )
}

type Store {
  Store(
    enter: Result(Nil, Error(AgentError)),
    admit: Result(List(BudgetEntry(String)), Error(AgentError)),
    finish: Result(Nil, Error(AgentError)),
  )
}

pub fn tests() -> TestSuite {
  describe("Provider admission", [
    it("refuse a retry without inheriting the initial admission", fn() {
      // Arrange
      let input = model_request()
      let first = ModelAttempt(AttemptId(nil), input)
      let retry = ModelAttempt(AttemptId(namespace_url), input)
      let events = new_subject()
      let steps = new_subject()
      let #(script, adapter) =
        scenario([Exchange(input, Error(Overloaded))], events, fn(_) {
          capabilities()
        })
      let refusal = selected_error(BudgetNotSet)
      let assert Ok(entries) = store().admit
      let failed = ModelFailed(entries, prior_failure(), ConsultBackoff)
      let denied = BudgetRefused(refusal)
      let initial = controls(steps, store())
      let later = controls(steps, Store(..store(), admit: Error(refusal)))
      // Act
      let original =
        admitted_request(input, adapter, initial, first.id, new_subject())
      let repeated =
        admitted_request(input, adapter, later, retry.id, new_subject())
      finish_fixture(script)
      send(steps, End)
      // Assert
      Observation(
        [original, repeated],
        get_steps(steps, []),
        load_script_events(events),
      )
      |> should
      |> be_equal(
        Observation(
          [Recorded(failed), Recorded(denied)],
          [
            Entered(first),
            Checked(first, first.id),
            Finished(first, first.id, failed),
            Entered(retry),
            Checked(retry, retry.id),
            Finished(retry, retry.id, denied),
          ],
          [Received(input), Closed([])],
        ),
      )
      |> or_fail_with(
        "Expected two distinct budget checks and one provider request",
      )
    }),
    it("reject a missing source before fallback selection", fn() {
      // Arrange
      let entry = MissingBody
      // Act
      let actual = check_selection(entry, refuse_selection)
      // Assert
      actual
      |> should
      |> be_equal(#(Error(selected_error(ContentRemoved)), [], [Closed([])]))
      |> or_fail_with(
        "Expected to reject a missing source before fallback selection",
      )
    }),
    it("withhold selection while the original dispatch is unresolved", fn() {
      // Arrange
      let entry = Started(model_key(), source_attempt())
      // Act
      let actual = check_selection(entry, refuse_selection)
      // Assert
      actual
      |> should
      |> be_equal(
        #(Error(selected_error(ModelStepUnavailable)), [], [Closed([])]),
      )
      |> or_fail_with(
        "Expected to withhold selection while the original dispatch is unresolved",
      )
    }),
    it("refuse a fallback record for another model step", fn() {
      // Arrange
      let entry =
        Settled(
          key(),
          source_attempt(),
          ModelFailed([], prior_failure(), ConsultBackoff),
        )
      // Act
      let actual = check_selection(entry, refuse_selection)
      // Assert
      actual
      |> should
      |> be_equal(#(Error(selected_error(ModelStepMismatch)), [], [Closed([])]))
      |> or_fail_with(
        "Expected to refuse a fallback record for another model step",
      )
    }),
    it("preserve a terminal source failure without selecting a provider", fn() {
      // Arrange
      let entry =
        Settled(
          model_key(),
          source_attempt(),
          ModelFailed([], prior_failure(), Terminal),
        )
      // Act
      let actual = check_selection(entry, refuse_selection)
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(None), [], [Closed([])]))
      |> or_fail_with(
        "Expected to preserve a terminal source failure without selecting a provider",
      )
    }),
    it("avoid a provider switch after budget refusal", fn() {
      // Arrange
      let entry =
        Settled(model_key(), source_attempt(), BudgetRefused(prior_failure()))
      // Act
      let actual = check_selection(entry, refuse_selection)
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(None), [], [Closed([])]))
      |> or_fail_with(
        "Expected to avoid a provider switch after budget refusal",
      )
    }),
    it("respect a harness decision to leave a recorded failure unchanged", fn() {
      // Arrange
      let entry = recorded_failure()
      // Act
      let actual = check_selection(entry, fn(_, _, _, _, _) { Ok(None) })
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(None), [], [Closed([])]))
      |> or_fail_with(
        "Expected to respect a harness decision to leave a recorded failure unchanged",
      )
    }),
    it("preserve a failure from the trusted route selector", fn() {
      // Arrange
      let entry = recorded_failure()
      // Act
      let actual =
        check_selection(entry, fn(_, _, _, _, _) { Error(prior_failure()) })
      // Assert
      actual
      |> should
      |> be_equal(#(Error(prior_failure()), [], [Closed([])]))
      |> or_fail_with(
        "Expected to preserve a failure from the trusted route selector",
      )
    }),
    it("reject reuse of the source attempt before provider lookup", fn() {
      // Arrange
      let entry = recorded_failure()
      // Act
      let actual =
        check_selection(entry, fn(_, _, _, _, _) { Ok(Some(source_attempt())) })
      // Assert
      actual
      |> should
      |> be_equal(#(Error(selected_error(AttemptConflict)), [], [Closed([])]))
      |> or_fail_with(
        "Expected to reject reuse of the source attempt before provider lookup",
      )
    }),
    it("resolve the destination only from the scoped registry", fn() {
      // Arrange
      let entry = recorded_failure()
      // Act
      let actual =
        check_selection(entry, fn(_, _, _, _, _) {
          Ok(Some(ModelAttempt(AttemptId(namespace_url), request([]))))
        })
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Error(
            agent_error_to_dream_error(AgentError(
              None,
              None,
              UnknownProvider(request([]).model.provider),
            )),
          ),
          [],
          [Closed([])],
        ),
      )
      |> or_fail_with(
        "Expected to resolve the destination only from the scoped registry",
      )
    }),
    it("refuse a different organization before looking up the failure", fn() {
      // Arrange
      let other = key()
      // Act
      let actual =
        observe_selection(
          other,
          fn(_) { panic as "Foreign read" },
          refuse_selection,
          [],
          store(),
        )
      // Assert
      actual
      |> should
      |> be_equal(#(Error(selected_error(ModelStepMismatch)), [], [Closed([])]))
      |> or_fail_with(
        "Expected to refuse a different organization before looking up the failure",
      )
    }),
    it("propagate a source read error before choosing a fallback", fn() {
      // Arrange
      let failure = prior_failure()
      // Act
      let actual =
        observe_selection(
          model_key(),
          fn(_) { Error(failure) },
          refuse_selection,
          [],
          store(),
        )
      // Assert
      actual
      |> should
      |> be_equal(#(Error(failure), [], [Closed([])]))
      |> or_fail_with(
        "Expected to propagate a source read error before choosing a fallback",
      )
    }),
    it("keep the selected attempt after a lost fallback acknowledgement", fn() {
      // Arrange
      let attempt = fallback_attempt()
      let input = attempt.request
      let assert Ok(entries) = store().admit
      let failure =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ProviderFailed(input.reference, CredentialsRejected),
        ))
      let failed = ModelFailed(entries, failure, Terminal)
      let exchanges = [Exchange(input, Error(CredentialsRejected))]
      let settings = Store(..store(), finish: Error(prior_failure()))
      // Act
      let actual =
        observe_selection(
          model_key(),
          fn(_) { Ok(recorded_failure()) },
          select_model,
          exchanges,
          settings,
        )
      // Assert
      actual
      |> should
      |> be_equal(
        #(
          Ok(Some(#(attempt.id, Unreconciled(failed, prior_failure())))),
          [
            Entered(attempt),
            Checked(attempt, attempt.id),
            Finished(attempt, attempt.id, failed),
          ],
          [Received(input), Closed([])],
        ),
      )
      |> or_fail_with(
        "Expected to keep the selected attempt after a lost fallback acknowledgement",
      )
    }),
    it(
      "dispatch only authorized history to the registered fallback at the selected effort",
      fn() {
        // Arrange
        let attempt = fallback_attempt()
        let input = attempt.request
        let assert Ok(entries) = store().admit
        let failure =
          agent_error_to_dream_error(AgentError(
            None,
            None,
            ProviderFailed(input.reference, CredentialsRejected),
          ))
        let failed = ModelFailed(entries, failure, Terminal)
        let exchanges = [Exchange(input, Error(CredentialsRejected))]
        let settings = store()
        // Act
        let actual =
          observe_selection(
            model_key(),
            fn(_) { Ok(recorded_failure()) },
            select_model,
            exchanges,
            settings,
          )
        // Assert
        actual
        |> should
        |> be_equal(
          #(
            Ok(Some(#(attempt.id, Recorded(failed)))),
            [
              Entered(attempt),
              Checked(attempt, attempt.id),
              Finished(attempt, attempt.id, failed),
            ],
            [Received(input), Closed([])],
          ),
        )
        |> or_fail_with(
          "Expected to dispatch only authorized history to the registered fallback at the selected effort",
        )
      },
    ),
    it("reject a different source reference at the same key", fn() {
      // Arrange
      let previous = source_attempt()
      let wrong =
        ModelAttempt(
          previous.id,
          ModelRequest(..previous.request, reference: "wrong"),
        )
      let entry =
        Settled(
          model_key(),
          wrong,
          ModelFailed([], prior_failure(), ConsultBackoff),
        )
      // Act
      let actual = check_selection(entry, refuse_selection)
      // Assert
      actual
      |> should
      |> be_equal(#(Error(selected_error(ModelStepMismatch)), [], [Closed([])]))
      |> or_fail_with(
        "Expected to reject a different source reference at the same key",
      )
    }),
    it("keep a successful original response out of fallback selection", fn() {
      // Arrange
      let attempt = source_attempt()
      let input = attempt.request
      let response =
        create_text_reply(
          "done",
          message_id: "original",
          usage: Usage(1, 2, 3, 4, 1, 1),
        )
      let receipt =
        ModelReceipt(
          input.reference,
          input.model.provider,
          input.model.id,
          response,
        )
      let entry = Settled(model_key(), attempt, ModelReceived([], receipt))
      // Act
      let actual = check_selection(entry, refuse_selection)
      // Assert
      actual
      |> should
      |> be_equal(#(Ok(None), [], [Closed([])]))
      |> or_fail_with(
        "Expected to keep a successful original response out of fallback selection",
      )
    }),

    it(
      "admit only the rebuilt fallback request and settle the destination receipt",
      fn() {
        // Arrange
        let attempt = fallback_attempt()
        let input = attempt.request
        let assert Ok(entries) = store().admit
        let response =
          create_text_reply(
            "received",
            message_id: "result",
            usage: Usage(1, 2, 3, 4, 1, 1),
          )
        let received =
          ModelReceived(
            entries,
            ModelReceipt(
              input.reference,
              input.model.provider,
              input.model.id,
              response,
            ),
          )
        // Act
        let actual =
          observe_fallback([Exchange(input, Ok(response))], store(), Ok(Nil))
        // Assert
        actual
        |> should
        |> be_equal(
          Observation(
            [Recorded(received)],
            [
              Entered(attempt),
              Checked(attempt, attempt.id),
              Finished(attempt, attempt.id, received),
            ],
            [Received(input), Closed([])],
          ),
        )
        |> or_fail_with(
          "Expected only the authorized history and fresh destination effort at every boundary",
        )
      },
    ),
    it("report a terminal fallback failure without another dispatch", fn() {
      // Arrange
      let attempt = fallback_attempt()
      let input = attempt.request
      let assert Ok(entries) = store().admit
      let failure =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ProviderFailed(input.reference, CredentialsRejected),
        ))
      let failed = ModelFailed(entries, failure, Terminal)
      // Act
      let actual =
        observe_fallback(
          [Exchange(input, Error(CredentialsRejected))],
          store(),
          Ok(Nil),
        )
      // Assert
      actual
      |> should
      |> be_equal(
        Observation(
          [Recorded(failed)],
          [
            Entered(attempt),
            Checked(attempt, attempt.id),
            Finished(attempt, attempt.id, failed),
          ],
          [Received(input), Closed([])],
        ),
      )
      |> or_fail_with(
        "Expected a recorded terminal failure and no automatic retry",
      )
    }),
    it(
      "stop before provider admission when the fallback journal is inaccessible",
      fn() {
        // Arrange
        let failure =
          agent_error_to_dream_error(AgentError(None, None, OwnershipLost))
        // Act
        let actual = observe_fallback([], store(), Error(failure))
        // Assert
        actual
        |> should
        |> be_equal(Observation([NotAdmitted(failure)], [], [Closed([])]))
        |> or_fail_with(
          "Expected no gate, charge or dispatch on a failed journal read",
        )
      },
    ),
    it("return a refused fallback turn without charging or dispatching", fn() {
      // Arrange
      let failure =
        agent_error_to_dream_error(AgentError(None, None, OwnershipLost))
      let settings = Store(..store(), enter: Error(failure))
      let attempt = fallback_attempt()
      // Act
      let actual = observe_fallback([], settings, Ok(Nil))
      // Assert
      actual
      |> should
      |> be_equal(
        Observation([NotAdmitted(failure)], [Entered(attempt)], [Closed([])]),
      )
      |> or_fail_with(
        "Expected gate refusal to prevent budget entry and dispatch",
      )
    }),
    it(
      "finish the fallback turn after budget refusal without contacting the provider",
      fn() {
        // Arrange
        let failure =
          agent_error_to_dream_error(AgentError(None, None, BudgetNotSet))
        let settings = Store(..store(), admit: Error(failure))
        let attempt = fallback_attempt()
        let refused = BudgetRefused(failure)
        // Act
        let actual = observe_fallback([], settings, Ok(Nil))
        // Assert
        actual
        |> should
        |> be_equal(
          Observation(
            [Recorded(refused)],
            [
              Entered(attempt),
              Checked(attempt, attempt.id),
              Finished(attempt, attempt.id, refused),
            ],
            [Closed([])],
          ),
        )
        |> or_fail_with(
          "Expected a finished turn with no fallback request sent",
        )
      },
    ),
    it(
      "keep a fallback receipt after losing its settlement acknowledgement",
      fn() {
        // Arrange
        let attempt = fallback_attempt()
        let input = attempt.request
        let failure =
          agent_error_to_dream_error(AgentError(None, None, OwnershipLost))
        let settings = Store(..store(), finish: Error(failure))
        let assert Ok(entries) = settings.admit
        let response =
          create_text_reply(
            "received",
            message_id: "result",
            usage: Usage(1, 2, 3, 4, 1, 1),
          )
        let received =
          ModelReceived(
            entries,
            ModelReceipt(
              input.reference,
              input.model.provider,
              input.model.id,
              response,
            ),
          )
        // Act
        let actual =
          observe_fallback([Exchange(input, Ok(response))], settings, Ok(Nil))
        // Assert
        actual
        |> should
        |> be_equal(
          Observation(
            [Unreconciled(received, failure)],
            [
              Entered(attempt),
              Checked(attempt, attempt.id),
              Finished(attempt, attempt.id, received),
            ],
            [Received(input), Closed([])],
          ),
        )
        |> or_fail_with(
          "Expected the original receipt and no duplicate after a failed settlement",
        )
      },
    ),
    it("report rate evidence with the original delay to the gate once", fn() {
      // Arrange
      let input = model_request()
      let attempt = ModelAttempt(AttemptId(nil), input)
      let assert Ok(entries) = store().admit
      let cause = RateLimited(Some(1750))
      let error =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ProviderFailed(input.reference, cause),
        ))
      let failed = ModelFailed(entries, error, ConsultGate)

      // Act
      let actual = observe([attempt], [Exchange(input, Error(cause))], store())

      // Assert
      actual
      |> should
      |> be_equal(
        Observation(
          [Recorded(failed)],
          [
            Entered(attempt),
            Checked(attempt, attempt.id),
            Finished(attempt, attempt.id, failed),
          ],
          [Received(input), Closed([])],
        ),
      )
      |> or_fail_with(
        "Expected the operation to report rate evidence with the original delay to the gate once",
      )
    }),
    it(
      "report a rate failure with a response identity through the same gate",
      fn() {
        // Arrange
        let input = model_request()
        let attempt = ModelAttempt(AttemptId(nil), input)
        let assert Ok(entries) = store().admit
        let cause = ResponseFailed("resp", "rate_limit_exceeded", "busy")
        let error =
          agent_error_to_dream_error(AgentError(
            None,
            None,
            ProviderFailed(input.reference, cause),
          ))
        let failed = ModelFailed(entries, error, ConsultGate)

        // Act
        let actual =
          observe([attempt], [Exchange(input, Error(cause))], store())

        // Assert
        actual
        |> should
        |> be_equal(
          Observation(
            [Recorded(failed)],
            [
              Entered(attempt),
              Checked(attempt, attempt.id),
              Finished(attempt, attempt.id, failed),
            ],
            [Received(input), Closed([])],
          ),
        )
        |> or_fail_with(
          "Expected the operation to report a rate failure with a response identity through the same gate",
        )
      },
    ),
    it("keep Bedrock throttling details when consulting the gate", fn() {
      // Arrange
      let input = model_request()
      let attempt = ModelAttempt(AttemptId(nil), input)
      let assert Ok(entries) = store().admit
      let cause = StreamRejected("throttlingException", "busy")
      let error =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ProviderFailed(input.reference, cause),
        ))
      let failed = ModelFailed(entries, error, ConsultGate)

      // Act
      let actual = observe([attempt], [Exchange(input, Error(cause))], store())

      // Assert
      actual
      |> should
      |> be_equal(
        Observation(
          [Recorded(failed)],
          [
            Entered(attempt),
            Checked(attempt, attempt.id),
            Finished(attempt, attempt.id, failed),
          ],
          [Received(input), Closed([])],
        ),
      )
      |> or_fail_with(
        "Expected the operation to keep Bedrock throttling details when consulting the gate",
      )
    }),
    it("keep an absent rate delay distinct from a supplied value", fn() {
      // Arrange
      let input = model_request()
      let attempt = ModelAttempt(AttemptId(nil), input)
      let assert Ok(entries) = store().admit
      let cause = RateLimited(None)
      let error =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ProviderFailed(input.reference, cause),
        ))
      let failed = ModelFailed(entries, error, ConsultGate)

      // Act
      let actual = observe([attempt], [Exchange(input, Error(cause))], store())

      // Assert
      actual
      |> should
      |> be_equal(
        Observation(
          [Recorded(failed)],
          [
            Entered(attempt),
            Checked(attempt, attempt.id),
            Finished(attempt, attempt.id, failed),
          ],
          [Received(input), Closed([])],
        ),
      )
      |> or_fail_with(
        "Expected the operation to keep an absent rate delay distinct from a supplied value",
      )
    }),
    it("leave the next step after overload to the backoff policy", fn() {
      // Arrange
      let input = model_request()
      let attempt = ModelAttempt(AttemptId(nil), input)
      let assert Ok(entries) = store().admit
      let cause = Overloaded
      let error =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ProviderFailed(input.reference, cause),
        ))
      let failed = ModelFailed(entries, error, ConsultBackoff)

      // Act
      let actual = observe([attempt], [Exchange(input, Error(cause))], store())

      // Assert
      actual
      |> should
      |> be_equal(
        Observation(
          [Recorded(failed)],
          [
            Entered(attempt),
            Checked(attempt, attempt.id),
            Finished(attempt, attempt.id, failed),
          ],
          [Received(input), Closed([])],
        ),
      )
      |> or_fail_with(
        "Expected the operation to leave the next step after overload to the backoff policy",
      )
    }),
    it("retain the connection failure for the existing policy", fn() {
      // Arrange
      let input = model_request()
      let attempt = ModelAttempt(AttemptId(nil), input)
      let assert Ok(entries) = store().admit
      let cause = ConnectionFailed("offline")
      let error =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ProviderFailed(input.reference, cause),
        ))
      let failed = ModelFailed(entries, error, ConsultBackoff)

      // Act
      let actual = observe([attempt], [Exchange(input, Error(cause))], store())

      // Assert
      actual
      |> should
      |> be_equal(
        Observation(
          [Recorded(failed)],
          [
            Entered(attempt),
            Checked(attempt, attempt.id),
            Finished(attempt, attempt.id, failed),
          ],
          [Received(input), Closed([])],
        ),
      )
      |> or_fail_with(
        "Expected the operation to retain the connection failure for the existing policy",
      )
    }),
    it("retain a broken stream without redispatching", fn() {
      // Arrange
      let input = model_request()
      let attempt = ModelAttempt(AttemptId(nil), input)
      let assert Ok(entries) = store().admit
      let cause = StreamBroken("interrupted")
      let error =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ProviderFailed(input.reference, cause),
        ))
      let failed = ModelFailed(entries, error, ConsultBackoff)

      // Act
      let actual = observe([attempt], [Exchange(input, Error(cause))], store())

      // Assert
      actual
      |> should
      |> be_equal(
        Observation(
          [Recorded(failed)],
          [
            Entered(attempt),
            Checked(attempt, attempt.id),
            Finished(attempt, attempt.id, failed),
          ],
          [Received(input), Closed([])],
        ),
      )
      |> or_fail_with(
        "Expected the operation to retain a broken stream without redispatching",
      )
    }),
    it("stop on a provider spending refusal", fn() {
      // Arrange
      let input = model_request()
      let attempt = ModelAttempt(AttemptId(nil), input)
      let assert Ok(entries) = store().admit
      let cause = SpendCapReached
      let error =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ProviderFailed(input.reference, cause),
        ))
      let failed = ModelFailed(entries, error, Terminal)

      // Act
      let actual = observe([attempt], [Exchange(input, Error(cause))], store())

      // Assert
      actual
      |> should
      |> be_equal(
        Observation(
          [Recorded(failed)],
          [
            Entered(attempt),
            Checked(attempt, attempt.id),
            Finished(attempt, attempt.id, failed),
          ],
          [Received(input), Closed([])],
        ),
      )
      |> or_fail_with(
        "Expected the operation to stop on a provider spending refusal",
      )
    }),
    it("treat rejected credentials as terminal", fn() {
      // Arrange
      let input = model_request()
      let attempt = ModelAttempt(AttemptId(nil), input)
      let assert Ok(entries) = store().admit
      let cause = CredentialsRejected
      let error =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ProviderFailed(input.reference, cause),
        ))
      let failed = ModelFailed(entries, error, Terminal)

      // Act
      let actual = observe([attempt], [Exchange(input, Error(cause))], store())

      // Assert
      actual
      |> should
      |> be_equal(
        Observation(
          [Recorded(failed)],
          [
            Entered(attempt),
            Checked(attempt, attempt.id),
            Finished(attempt, attempt.id, failed),
          ],
          [Received(input), Closed([])],
        ),
      )
      |> or_fail_with(
        "Expected the operation to treat rejected credentials as terminal",
      )
    }),
    it("retain the full typed request rejection", fn() {
      // Arrange
      let input = model_request()
      let attempt = ModelAttempt(AttemptId(nil), input)
      let assert Ok(entries) = store().admit
      let cause = RequestRejected(400, "bad_request", "invalid")
      let error =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ProviderFailed(input.reference, cause),
        ))
      let failed = ModelFailed(entries, error, Terminal)

      // Act
      let actual = observe([attempt], [Exchange(input, Error(cause))], store())

      // Assert
      actual
      |> should
      |> be_equal(
        Observation(
          [Recorded(failed)],
          [
            Entered(attempt),
            Checked(attempt, attempt.id),
            Finished(attempt, attempt.id, failed),
          ],
          [Received(input), Closed([])],
        ),
      )
      |> or_fail_with(
        "Expected the operation to retain the full typed request rejection",
      )
    }),
    it("stop when the encoder refuses the request", fn() {
      // Arrange
      let input = model_request()
      let attempt = ModelAttempt(AttemptId(nil), input)
      let assert Ok(entries) = store().admit
      let cause = InvalidRequest(UnsupportedModelOptions)
      let error =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ProviderFailed(input.reference, cause),
        ))
      let failed = ModelFailed(entries, error, Terminal)

      // Act
      let actual = observe([attempt], [Exchange(input, Error(cause))], store())

      // Assert
      actual
      |> should
      |> be_equal(
        Observation(
          [Recorded(failed)],
          [
            Entered(attempt),
            Checked(attempt, attempt.id),
            Finished(attempt, attempt.id, failed),
          ],
          [Received(input), Closed([])],
        ),
      )
      |> or_fail_with(
        "Expected the operation to stop when the encoder refuses the request",
      )
    }),
    it("avoid inventing guidance for an unknown error event", fn() {
      // Arrange
      let input = model_request()
      let attempt = ModelAttempt(AttemptId(nil), input)
      let assert Ok(entries) = store().admit
      let cause = StreamRejected("other", "rejected")
      let error =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ProviderFailed(input.reference, cause),
        ))
      let failed = ModelFailed(entries, error, NoGuidance)

      // Act
      let actual = observe([attempt], [Exchange(input, Error(cause))], store())

      // Assert
      actual
      |> should
      |> be_equal(
        Observation(
          [Recorded(failed)],
          [
            Entered(attempt),
            Checked(attempt, attempt.id),
            Finished(attempt, attempt.id, failed),
          ],
          [Received(input), Closed([])],
        ),
      )
      |> or_fail_with(
        "Expected the operation to avoid inventing guidance for an unknown error event",
      )
    }),
    it(
      "skip both admission callbacks and dispatch for a mismatched provider",
      fn() {
        // Arrange
        let input = request([])
        let attempt = ModelAttempt(AttemptId(nil), input)
        let exchange = Exchange(input, Error(Overloaded))
        let reason =
          agent_error_to_dream_error(AgentError(
            None,
            None,
            ProviderFailed(input.reference, ProviderMismatch),
          ))

        // Act
        let actual = observe([attempt], [exchange], store())

        // Assert
        actual
        |> should
        |> be_equal(
          Observation([NotAdmitted(reason)], [], [Closed([exchange])]),
        )
        |> or_fail_with(
          "Expected the operation to skip both admission callbacks and dispatch for a mismatched provider",
        )
      },
    ),
    it("refuse mismatched private provider state before admission", fn() {
      // Arrange
      let prior = ProviderState("wrong", "scope", "private", [])
      let input = ModelRequest(..model_request(), state: Some(prior))
      let attempt = ModelAttempt(AttemptId(nil), input)
      let exchange = Exchange(input, Error(Overloaded))
      let reason =
        agent_error_to_dream_error(AgentError(
          None,
          None,
          ProviderFailed(input.reference, StateMismatch),
        ))

      // Act
      let actual = observe([attempt], [exchange], store())

      // Assert
      actual
      |> should
      |> be_equal(Observation([NotAdmitted(reason)], [], [Closed([exchange])]))
      |> or_fail_with(
        "Expected the operation to refuse mismatched private provider state before admission",
      )
    }),
    it("skip the budgets and adapter when the turn is refused", fn() {
      // Arrange
      let input = model_request()
      let attempt = ModelAttempt(AttemptId(nil), input)
      let exchange = Exchange(input, Error(Overloaded))
      let reason =
        agent_error_to_dream_error(AgentError(None, None, OwnershipLost))
      let backend = Store(..store(), enter: Error(reason))

      // Act
      let actual = observe([attempt], [exchange], backend)

      // Assert
      actual
      |> should
      |> be_equal(
        Observation([NotAdmitted(reason)], [Entered(attempt)], [
          Closed([exchange]),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to skip the budgets and adapter when the turn is refused",
      )
    }),
    it("release the acquired turn without dispatch on unbounded exposure", fn() {
      // Arrange
      let input = model_request()
      let attempt = ModelAttempt(AttemptId(nil), input)
      let exchange = Exchange(input, Error(Overloaded))
      let reason =
        agent_error_to_dream_error(AgentError(None, None, ExposureUnbounded))
      let backend = Store(..store(), admit: Error(reason))
      let refused = BudgetRefused(reason)

      // Act
      let actual = observe([attempt], [exchange], backend)

      // Assert
      actual
      |> should
      |> be_equal(
        Observation(
          [Recorded(refused)],
          [
            Entered(attempt),
            Checked(attempt, attempt.id),
            Finished(attempt, attempt.id, refused),
          ],
          [Closed([exchange])],
        ),
      )
      |> or_fail_with(
        "Expected the operation to release the acquired turn without dispatch on unbounded exposure",
      )
    }),
    it("preserve both a budget refusal and a failed release", fn() {
      // Arrange
      let input = model_request()
      let attempt = ModelAttempt(AttemptId(nil), input)
      let exchange = Exchange(input, Error(Overloaded))
      let reason =
        agent_error_to_dream_error(AgentError(None, None, BudgetNotSet))
      let lost = agent_error_to_dream_error(AgentError(None, None, RunChanged))
      let backend = Store(..store(), admit: Error(reason), finish: Error(lost))
      let refused = BudgetRefused(reason)

      // Act
      let actual = observe([attempt], [exchange], backend)

      // Assert
      actual
      |> should
      |> be_equal(
        Observation(
          [Unreconciled(refused, lost)],
          [
            Entered(attempt),
            Checked(attempt, attempt.id),
            Finished(attempt, attempt.id, refused),
          ],
          [Closed([exchange])],
        ),
      )
      |> or_fail_with(
        "Expected the operation to preserve both a budget refusal and a failed release",
      )
    }),
    it(
      "return measured usage and rate observations for all admitted budgets",
      fn() {
        // Arrange
        let input = model_request()
        let attempt = ModelAttempt(AttemptId(nil), input)
        let assert Ok(entries) = store().admit
        let initial =
          create_text_reply(
            "received",
            message_id: "result",
            usage: Usage(1, 2, 3, 4, 1, 1),
          )
        let observation =
          RateObservation("workspace", from_unix_seconds(1), [
            RateCounter("requests", Some(0), None),
          ])
        let response =
          ModelResponse(..initial, rate_observation: Some(observation))
        let received =
          ModelReceived(
            entries,
            ModelReceipt(
              input.reference,
              input.model.provider,
              input.model.id,
              response,
            ),
          )

        // Act
        let actual =
          observe([attempt], [Exchange(input, Ok(response))], store())

        // Assert
        actual
        |> should
        |> be_equal(
          Observation(
            [Recorded(received)],
            [
              Entered(attempt),
              Checked(attempt, attempt.id),
              Finished(attempt, attempt.id, received),
            ],
            [Received(input), Closed([])],
          ),
        )
        |> or_fail_with(
          "Expected the operation to return measured usage and rate observations for all admitted budgets",
        )
      },
    ),
    it("retain a successful receipt when accounting fails", fn() {
      // Arrange
      let input = model_request()
      let attempt = ModelAttempt(AttemptId(nil), input)
      let assert Ok(entries) = store().admit
      let initial =
        create_text_reply(
          "received",
          message_id: "result",
          usage: Usage(1, 2, 3, 4, 1, 1),
        )
      let observation =
        RateObservation("workspace", from_unix_seconds(1), [
          RateCounter("requests", Some(0), None),
        ])
      let response =
        ModelResponse(..initial, rate_observation: Some(observation))
      let received =
        ModelReceived(
          entries,
          ModelReceipt(
            input.reference,
            input.model.provider,
            input.model.id,
            response,
          ),
        )
      let lost =
        agent_error_to_dream_error(AgentError(None, None, OwnershipLost))
      let backend = Store(..store(), finish: Error(lost))

      // Act
      let actual = observe([attempt], [Exchange(input, Ok(response))], backend)

      // Assert
      actual
      |> should
      |> be_equal(
        Observation(
          [Unreconciled(received, lost)],
          [
            Entered(attempt),
            Checked(attempt, attempt.id),
            Finished(attempt, attempt.id, received),
          ],
          [Received(input), Closed([])],
        ),
      )
      |> or_fail_with(
        "Expected the operation to retain a successful receipt when accounting fails",
      )
    }),
    it(
      "retain a failed provider response and the failed accounting write",
      fn() {
        // Arrange
        let input = model_request()
        let attempt = ModelAttempt(AttemptId(nil), input)
        let assert Ok(entries) = store().admit
        let cause = StreamBroken("partial")
        let error =
          agent_error_to_dream_error(AgentError(
            None,
            None,
            ProviderFailed(input.reference, cause),
          ))
        let failed = ModelFailed(entries, error, ConsultBackoff)
        let lost =
          agent_error_to_dream_error(AgentError(None, None, OwnershipLost))
        let backend = Store(..store(), finish: Error(lost))

        // Act
        let actual =
          observe([attempt], [Exchange(input, Error(cause))], backend)

        // Assert
        actual
        |> should
        |> be_equal(
          Observation(
            [Unreconciled(failed, lost)],
            [
              Entered(attempt),
              Checked(attempt, attempt.id),
              Finished(attempt, attempt.id, failed),
            ],
            [Received(input), Closed([])],
          ),
        )
        |> or_fail_with(
          "Expected the operation to retain a failed provider response and the failed accounting write",
        )
      },
    ),
    it(
      "acquire a new turn and budget transaction for a caller directed retry",
      fn() {
        // Arrange
        let input = model_request()
        let attempt = ModelAttempt(AttemptId(nil), input)
        let assert Ok(entries) = store().admit
        let cause = Overloaded
        let error =
          agent_error_to_dream_error(AgentError(
            None,
            None,
            ProviderFailed(input.reference, cause),
          ))
        let initial =
          create_text_reply(
            "received",
            message_id: "result",
            usage: Usage(1, 2, 3, 4, 1, 1),
          )
        let observation =
          RateObservation("workspace", from_unix_seconds(1), [
            RateCounter("requests", Some(0), None),
          ])
        let response =
          ModelResponse(..initial, rate_observation: Some(observation))
        let received =
          ModelReceived(
            entries,
            ModelReceipt(
              input.reference,
              input.model.provider,
              input.model.id,
              response,
            ),
          )
        let next = ModelAttempt(AttemptId(namespace_url), input)
        let failed = ModelFailed(entries, error, ConsultBackoff)

        // Act
        let actual =
          observe(
            [attempt, next],
            [Exchange(input, Error(cause)), Exchange(input, Ok(response))],
            store(),
          )

        // Assert
        actual
        |> should
        |> be_equal(
          Observation(
            [Recorded(failed), Recorded(received)],
            [
              Entered(attempt),
              Checked(attempt, attempt.id),
              Finished(attempt, attempt.id, failed),
              Entered(next),
              Checked(next, next.id),
              Finished(next, next.id, received),
            ],
            [Received(input), Received(input), Closed([])],
          ),
        )
        |> or_fail_with(
          "Expected the operation to acquire a new turn and budget transaction for a caller directed retry",
        )
      },
    ),
  ])
}

fn model_request() -> ModelRequest {
  ModelRequest(..request([]), model: scripted_model())
}

fn store() -> Store {
  Store(
    Ok(Nil),
    Ok([BudgetEntry("team", ReportedSpend), BudgetEntry("run", Reservation)]),
    Ok(Nil),
  )
}

fn controls(
  steps: Subject(Step),
  store: Store,
) -> Admission(AttemptId, String) {
  Admission(
    enter: fn(attempt) {
      send(steps, Entered(attempt))
      case store.enter {
        Ok(Nil) -> Ok(attempt.id)
        Error(reason) -> Error(reason)
      }
    },
    admit: fn(attempt, turn) {
      send(steps, Checked(attempt, turn))
      store.admit
    },
    finish: fn(attempt, turn, outcome) {
      send(steps, Finished(attempt, turn, outcome))
      store.finish
    },
  )
}

fn observe(
  attempts: List(ModelAttempt),
  exchanges: List(Exchange),
  store: Store,
) -> Observation {
  let events = new_subject()
  let steps = new_subject()
  let admission = controls(steps, store)
  let #(script, provider) =
    scenario(exchanges, events, fn(_) { capabilities() })
  let results =
    map(attempts, fn(attempt) {
      admitted_request(
        attempt.request,
        provider,
        admission,
        attempt.id,
        new_subject(),
      )
    })
  finish_fixture(script)
  send(steps, End)
  Observation(results, get_steps(steps, []), load_script_events(events))
}

fn get_steps(steps: Subject(Step), seen: List(Step)) -> List(Step) {
  case receive_forever(steps) {
    End -> reverse(seen)
    step -> get_steps(steps, [step, ..seen])
  }
}

fn fallback_attempt() -> ModelAttempt {
  ModelAttempt(
    AttemptId(namespace_url),
    ModelRequest(
      ..model_request(),
      messages: allowed_messages(),
      effort: HighEffort,
    ),
  )
}

fn observe_fallback(
  exchanges: List(Exchange),
  store: Store,
  access: Result(Nil, Error(AgentError)),
) -> Observation {
  let events = new_subject()
  let steps = new_subject()
  let #(script, provider) =
    scenario(exchanges, events, fn(_) { capabilities() })
  let #(entries, audience) = fallback_journal()
  let request =
    ModelRequest(
      ..model_request(),
      effort: HighEffort,
      messages: [UserMessage([UserText("unreviewed")])],
      state: Some(ProviderState("previous", "lab", "old", [])),
    )
  let result =
    fallback_dispatch(
      ModelAttempt(AttemptId(namespace_url), request),
      provider,
      controls(steps, store),
      entries,
      fn(journal, readers) {
        case access {
          Ok(Nil) -> read_for_audience(journal, readers)
          Error(reason) -> Error(reason)
        }
      },
      audience,
      new_subject(),
    )
  finish_fixture(script)
  send(steps, End)
  Observation([result], get_steps(steps, []), load_script_events(events))
}

fn model_key() {
  let original = key()
  ModelKey(
    ..original,
    scope: ModelScope(
      ..original.scope,
      organization: "studio",
      reference: request([]).reference,
    ),
  )
}

fn source_attempt() {
  ModelAttempt(AttemptId(nil), request([]))
}

fn prior_failure() {
  agent_error_to_dream_error(AgentError(
    None,
    None,
    ProviderFailed(request([]).reference, Overloaded),
  ))
}

fn selected_error(reason) {
  agent_error_to_dream_error(AgentError(
    Some(model_key().scope.run),
    None,
    reason,
  ))
}

fn recorded_failure() {
  Settled(
    model_key(),
    source_attempt(),
    ModelFailed([], prior_failure(), ConsultBackoff),
  )
}

fn refuse_selection(_, _, _, _, _) {
  panic as "An ineligible record reached fallback selection"
}

fn select_model(actual, id, model, reason, guidance) {
  let assert True =
    #(actual, id, model, reason, guidance)
    == #(
      model_key(),
      source_attempt().id,
      request([]).model,
      prior_failure(),
      ConsultBackoff,
    )
  let next =
    ModelRequest(
      ..model_request(),
      effort: HighEffort,
      messages: [UserMessage([UserText("private")])],
      state: Some(ProviderState("old", "studio", "private", [])),
    )
  Ok(Some(ModelAttempt(AttemptId(namespace_url), next)))
}

fn observe_selection(key, load, select, exchanges, settings) {
  let events = new_subject()
  let steps = new_subject()
  let #(script, provider) =
    scenario(exchanges, events, fn(_) { capabilities() })
  let assert Ok(registry) =
    create_config() |> add_provider(provider) |> validate_config
  let #(entries, audience) = fallback_journal()
  let routes =
    FallbackStore(
      registry,
      load,
      select,
      entries,
      read_for_audience,
      controls(steps, settings),
    )
  let result = selected_fallback(key, routes, audience, new_subject())
  finish_fixture(script)
  send(steps, End)
  #(result, get_steps(steps, []), load_script_events(events))
}

fn check_selection(entry, select) {
  observe_selection(model_key(), fn(_) { Ok(entry) }, select, [], store())
}
