//// Hold the budget callback open across commit and takeover in PostgreSQL.

import dream_agent/action.{AttemptId}
import dream_agent/anthropic_test.{request}
import dream_agent/error.{AgentError, agent_error_to_dream_error}
import dream_agent/history_test.{
  allowed_messages, fallback_journal, read_for_audience,
}
import dream_agent/message.{UserMessage, UserText}
import dream_agent/mock_model.{Closed}
import dream_agent/outcome.{OwnershipLost}
import dream_agent/provider.{
  Admission, BudgetRefused, HighEffort, ModelAttempt, ModelRequest,
  ProviderState, Unreconciled,
}
import dream_uuid.{from_string, to_string}
import gleam/erlang/process.{new_subject}
import gleam/io.{println}
import gleam/option.{None, Some}
import script_support.{load_script_events}
import snippets/adapter.{capabilities}
import snippets/fallback_dispatch.{fallback_dispatch}
import snippets/finish_fixture.{finish_fixture}
import snippets/scenario.{scenario}
import snippets/scripted_model.{scripted_model}

pub fn main() -> Nil {
  let assert Ok(id) = from_string(exchange("destination"))
  let events = new_subject()
  let #(script, provider) = scenario([], events, fn(_) { capabilities() })
  let #(entries, audience) = fallback_journal()
  let input =
    ModelRequest(
      ..request([UserMessage([UserText("private")])]),
      model: scripted_model(),
      effort: HighEffort,
      state: Some(ProviderState("source", "initial", "private", [])),
    )
  let expected =
    ModelAttempt(
      AttemptId(id),
      ModelRequest(..input, messages: allowed_messages(), state: None),
    )
  let failure =
    agent_error_to_dream_error(AgentError(None, None, OwnershipLost))
  let admission =
    Admission(
      enter: fn(attempt) {
        let assert True = attempt == expected
        Ok(attempt.id)
      },
      admit: fn(attempt, turn) {
        let assert True = attempt == expected
        let assert True = turn == attempt.id
        let AttemptId(reference) = turn
        let model = attempt.request.model
        let assert "takeover" =
          exchange(
            "admit "
            <> to_string(reference)
            <> " "
            <> model.provider
            <> " "
            <> model.id,
          )
        Error(failure)
      },
      finish: fn(attempt, turn, outcome) {
        let assert True = attempt == expected
        let assert True = turn == attempt.id
        let assert True = outcome == BudgetRefused(failure)
        Error(failure)
      },
    )
  let result =
    fallback_dispatch(
      ModelAttempt(AttemptId(id), input),
      provider,
      admission,
      entries,
      read_for_audience,
      audience,
      new_subject(),
    )
  finish_fixture(script)
  let assert [Closed([])] = load_script_events(events)
  let assert True = result == Unreconciled(BudgetRefused(failure), failure)
  println("unreconciled " <> to_string(id))
}

@external(erlang, "dream_agent_model_step_fixture", "exchange")
fn exchange(command: String) -> String
