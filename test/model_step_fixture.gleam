//// A new VM drives each invocation against the same private test cluster.
//// Only the observer gets the scripted response. Recovery reads its saved text.

import dream_agent/action.{type AttemptId, AttemptId}
import dream_agent/driver.{
  type ModelEntry, type ModelKey, type ModelProgress, Advanced, MissingBody,
  ModelScope, Reconcile, Settled, Started, Unconfirmed, Vacant,
}
import dream_agent/error.{type AgentError}
import dream_agent/message.{AssistantText}
import dream_agent/mock_model.{Closed, Exchange, Received}
import dream_agent/outcome.{ContentRemoved, OwnershipLost}
import dream_agent/provider.{
  type ModelAttempt, type ModelResponse, Admission, ModelAttempt, ModelReceipt,
  ModelReceived, ModelRequest, ModelResponse, create_settings, provider,
  run_request,
}
import dream_agent/turn.{type State, Produced, create_state, get_plan}
import dream_errors.{type Error}
import dream_uuid.{from_string}
import gleam/erlang/process.{new_subject, receive_forever}
import gleam/io.{println}
import gleam/string.{split}
import model_step_support.{attempt, key, problem, receipt, settings}
import snippets/adapter.{capabilities}
import snippets/calculator.{calculator}
import snippets/durable_model.{durable_model}
import snippets/finish_fixture.{finish_fixture}
import snippets/scenario.{scenario}
import snippets/scripted_model.{scripted_model}

pub fn main() -> Nil {
  let assert [reference, id] = split(exchange("fixture"), "|")
  let assert Ok(uuid) = from_string(id)
  let scope = ModelScope(..key().scope, reference:)
  let expected =
    ModelAttempt(AttemptId(uuid), ModelRequest(..attempt().request, reference:))
  let state = create_state(calculator(scripted_model()), input: 21, reference:)
  let progress =
    durable_model(state, load(_, expected), scope:, settings: settings())
  print_progress(progress, expected)
}

fn print_progress(
  progress: Result(ModelProgress(Nil, Int, String), Error(AgentError)),
  expected: ModelAttempt,
) -> Nil {
  case progress {
    Ok(Advanced(sent, next)) -> print_advanced(sent, expected.id, next)
    Ok(Reconcile(sent)) -> print_reconciliation(sent, expected.id)
    Ok(Unconfirmed(sent, ModelReceived([], returned), reason)) ->
      print_unconfirmed(sent, expected, returned.response, reason)
    _ -> print_removed(progress)
  }
}

fn print_advanced(
  sent: AttemptId,
  id: AttemptId,
  next: State(Nil, Int),
) -> Nil {
  let assert True = sent == id
  let assert Ok(Produced(42)) = get_plan(next)
  println("advanced")
}

fn print_reconciliation(sent: AttemptId, id: AttemptId) -> Nil {
  let assert True = sent == id
  println("reconcile")
}

fn print_unconfirmed(
  sent: AttemptId,
  expected: ModelAttempt,
  returned: ModelResponse,
  reason: Error(AgentError),
) -> Nil {
  let assert True =
    #(sent, returned, reason)
    == #(
      expected.id,
      response(expected.request.reference),
      problem(OwnershipLost),
    )
  println("unconfirmed")
}

fn print_removed(
  progress: Result(ModelProgress(Nil, Int, String), Error(AgentError)),
) -> Nil {
  let assert True = progress == Error(problem(ContentRemoved))
  println("removed")
}

fn load(
  address: ModelKey,
  expected: ModelAttempt,
) -> Result(ModelEntry(Nil, String), Error(AgentError)) {
  let original = serialize(#(address, expected))
  parse_entry(split(exchange("load"), "|"), address, expected, original)
}

fn parse_entry(
  fields: List(String),
  address: ModelKey,
  expected: ModelAttempt,
  original: String,
) -> Result(ModelEntry(Nil, String), Error(AgentError)) {
  case fields {
    ["vacant"] -> Ok(vacant(address, expected))
    ["started", stored] if stored == original -> Ok(Started(address, expected))
    ["finished", stored, text] if stored == original ->
      Ok(restore_entry(address, expected, text))
    ["removed"] -> Ok(MissingBody)
    _ -> Error(problem(OwnershipLost))
  }
}

fn restore_entry(
  address: ModelKey,
  expected: ModelAttempt,
  text: String,
) -> ModelEntry(Nil, String) {
  // This fixture's codec varies the returned assistant text only.
  let response =
    ModelResponse(..response(address.scope.reference), parts: [
      AssistantText(text),
    ])
  let saved =
    ModelReceipt(..receipt(), reference: address.scope.reference, response:)
  Settled(address, expected, ModelReceived([], saved))
}

fn response(reference: String) -> ModelResponse {
  ModelResponse(..receipt().response, message_id: "answer-" <> reference)
}

fn vacant(
  address: ModelKey,
  expected: ModelAttempt,
) -> ModelEntry(Nil, String) {
  let observed = new_subject()
  let #(script, scripted) =
    scenario(
      [Exchange(expected.request, Ok(response(address.scope.reference)))],
      observed,
      fn(_) { capabilities() },
    )
  // Check from a separate session at the actual send boundary, before
  // delegating to the local script. No transport or network is involved.
  let observer =
    provider(
      name: expected.request.model.provider,
      settings: create_settings(),
      describe: fn(_) { capabilities() },
      send: fn(_, request, events) {
        let assert "visible" = exchange("dispatch")
        let assert Ok(result) = run_request(request, scripted, events:)
        Ok(result.response)
      },
    )
  let admission =
    Admission(
      fn(_) { Ok(Nil) },
      fn(candidate, _) {
        let assert True = candidate == expected
        let assert "committed" =
          exchange("admit " <> serialize(#(address, candidate)))
        Ok([])
      },
      fn(candidate, _, outcome) {
        finish_fixture(script)
        let assert Received(sent) = receive_forever(observed)
        let assert Closed([]) = receive_forever(observed)
        let assert True = sent == candidate.request
        let assert ModelReceived([], received) = outcome
        let assert True =
          received.response.message_id == "answer-" <> address.scope.reference
        let assert [AssistantText(text)] = received.response.parts
        case exchange("finish " <> text) {
          "committed" -> Ok(Nil)
          _ -> Error(problem(OwnershipLost))
        }
      },
    )
  Vacant(expected.id, observer, admission, new_subject())
}

@external(erlang, "dream_agent_model_step_fixture", "exchange")
fn exchange(command: String) -> String

@external(erlang, "dream_agent_model_step_fixture", "serialize")
fn serialize(value: #(ModelKey, ModelAttempt)) -> String
