//// A new VM drives each invocation against the same private test cluster.
//// Only the observer gets the scripted response. Recovery reads its saved text.

import dream_agent/action.{type AttemptId, AttemptId}
import dream_agent/driver.{
  type ModelEntry, type ModelKey, type ModelProgress, Advanced, MissingBody,
  ModelScope, Reconcile, Settled, Started, Unconfirmed, Vacant,
}
import dream_agent/error.{type AgentError}
import dream_agent/message.{AssistantText}
import dream_agent/mock_model.{Closed, Exchange, Received, create_text_reply}
import dream_agent/outcome.{
  ContentRemoved, ModelStepUnavailable, ModelTaskInterrupted, OwnershipLost,
}
import dream_agent/provider.{
  type ModelAttempt, type ModelResponse, Admission, ModelAttempt, ModelReceipt,
  ModelReceived, ModelRequest, ModelResponse, create_settings, provider,
  run_request,
}
import dream_agent/turn.{
  type State, NeedModel, Produced, apply_reply, create_reply, create_state,
  get_plan,
}
import dream_agent/usage.{Usage}
import dream_errors.{type Error}
import dream_uuid.{from_string}
import gleam/erlang/process.{
  type Subject, new_subject, receive_forever, send, spawn,
}
import gleam/io.{println}
import gleam/string.{split}
import model_step_support.{attempt, key, problem, receipt, settings}
import snippets/adapter.{capabilities}
import snippets/calculator.{calculator}
import snippets/durable_model.{durable_model}
import snippets/finish_fixture.{finish_fixture}
import snippets/model_task.{drive_task, interrupt_task}
import snippets/scenario.{scenario}
import snippets/scripted_model.{scripted_model}

pub fn main() -> Nil {
  let assert [reference, id, mode] = split(exchange("fixture"), "|")
  let assert Ok(uuid) = from_string(id)
  let scope = ModelScope(..key().scope, reference:)
  let expected =
    ModelAttempt(AttemptId(uuid), ModelRequest(..attempt().request, reference:))
  let state = create_state(calculator(scripted_model()), input: 21, reference:)
  print_progress(route_fixture(mode, state, expected, scope), expected)
}

fn route_fixture(mode, state, expected, scope) {
  case mode {
    "standalone" -> submit_local(state, expected, scope)
    "interrupt" -> run_interruptible(state, expected, scope)
    _ ->
      durable_model(
        state,
        load(_, expected, new_subject()),
        scope:,
        settings: settings(),
      )
  }
}

fn submit_local(state, expected, scope) {
  let assert Ok(NeedModel(step)) = get_plan(state)
  let response =
    create_text_reply("43", message_id: "local", usage: Usage(1, 2, 0, 0, 1, 0))
  let assert Ok(local) =
    apply_reply(state, create_reply(step, result: Ok(response)))
  let assert Ok(Produced(43)) = get_plan(local)
  durable_model(
    local,
    load(_, expected, new_subject()),
    scope:,
    settings: settings(),
  )
}

// Wait for PostgreSQL to choose the outcome before interrupting the
// worker. The worker never sees which transaction outcome was selected.
fn run_interruptible(state, expected, scope) {
  let ready = new_subject()
  let _controller =
    spawn(fn() {
      let started = new_subject()
      let signal = new_subject()
      send(ready, #(started, signal))
      let task = receive_forever(started)
      let Nil = receive_forever(signal)
      interrupt_task(task)
    })
  let #(started, signal) = receive_forever(ready)
  drive_task(
    state,
    load(_, expected, signal),
    started,
    scope:,
    settings: settings(),
  )
}

fn print_progress(
  progress: Result(ModelProgress(Nil, Int, String), Error(AgentError)),
  expected: ModelAttempt,
) -> Nil {
  case progress {
    Error(reason) -> print_rejected(reason, progress)
    Ok(Advanced(sent, next)) -> print_advanced(sent, expected.id, next)
    Ok(Reconcile(sent)) -> print_reconciliation(sent, expected.id)
    Ok(Unconfirmed(sent, ModelReceived([], returned), reason)) ->
      print_unconfirmed(sent, expected, returned.response, reason)
    _ -> print_failure(progress)
  }
}

fn print_rejected(reason, progress) {
  case reason == problem(ModelStepUnavailable) {
    True -> println("rejected")
    False -> print_failure(progress)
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

fn print_failure(
  progress: Result(ModelProgress(Nil, Int, String), Error(AgentError)),
) -> Nil {
  case progress == Error(problem(ModelTaskInterrupted)) {
    True -> println("stopped")
    False -> {
      let assert True = progress == Error(problem(ContentRemoved))
      println("removed")
    }
  }
}

fn load(
  address: ModelKey,
  expected: ModelAttempt,
  signal: Subject(Nil),
) -> Result(ModelEntry(Nil, String), Error(AgentError)) {
  let original = serialize(#(address, expected))
  parse_entry(split(exchange("load"), "|"), address, expected, original, signal)
}

fn parse_entry(
  fields: List(String),
  address: ModelKey,
  expected: ModelAttempt,
  original: String,
  signal: Subject(Nil),
) -> Result(ModelEntry(Nil, String), Error(AgentError)) {
  case fields {
    ["vacant"] -> Ok(vacant(address, expected, signal))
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
  signal: Subject(Nil),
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
        handle_settlement(exchange("finish " <> text), signal)
      },
    )
  Vacant(expected.id, observer, admission, new_subject())
}

fn handle_settlement(answer, signal) {
  case answer {
    "committed" -> Ok(Nil)
    "stop" -> wait_for_stop(signal)
    _ -> Error(problem(OwnershipLost))
  }
}

fn wait_for_stop(signal) {
  send(signal, Nil)
  receive_forever(new_subject())
}

@external(erlang, "dream_agent_model_step_fixture", "exchange")
fn exchange(command: String) -> String

@external(erlang, "dream_agent_model_step_fixture", "serialize")
fn serialize(value: #(ModelKey, ModelAttempt)) -> String
