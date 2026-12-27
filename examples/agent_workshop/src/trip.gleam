//// Ask for missing information before drafting a packing reminder.

import connection.{type Backend}
import dream_agent/agent.{add_guardrail}
import dream_agent/guardrail.{Pass, Trip, input_guardrail}
import dream_agent/message.{UserMessage, UserText}
import dream_agent/schema.{enum_schema}
import dream_agent/turn.{
  type ModelWork, InputAnswer, NeedInput, Produced, apply_reply,
  create_input_state, create_reply, create_state, get_plan, get_request_input,
}
import gleam/json
import gleam/result.{map_error, try}
import gleam/string.{contains, lowercase}
import workshop.{
  type Problem, Rejected, Unexpected, assistant, finish, get_arguments,
  print_result, run_command,
}

/// Run the trip example with command-line input.
///
/// ```gleam
/// import trip
///
/// pub fn example() {
///   trip.main()
/// }
/// ```
pub fn main() -> Nil {
  run_command(run_scenario)
}

/// Ask for the forecast or draft a reminder with the supplied weather.
///
/// ```gleam
/// import trip
///
/// pub fn example(backend) {
///   trip.run_trip(backend, "Lisbon", ["rain"])
/// }
/// ```
pub fn run_trip(
  backend: Backend,
  place: String,
  answers: List(String),
) -> Result(String, Problem) {
  let choices = enum_schema(#("rain", "a raincoat"), [#("sun", "a sun hat")])
  let state =
    create_input_state(
      question: "What is the forecast, rain or sun?",
      answer: choices,
      reference: "forecast",
    )
  use plan <- try(
    get_plan(state)
    |> map_error(Rejected("Request rejected.", _)),
  )
  handle_answer(backend, plan, state, answers, place)
}

fn run_scenario(backend) {
  case get_arguments() {
    [place] -> run_trip(backend, place, []) |> print_result
    [place, weather] -> run_trip(backend, place, [weather]) |> print_result
    _ ->
      print_result(
        Error(Unexpected("Supply a destination and optionally rain or sun.")),
      )
  }
}

fn handle_answer(backend, plan, state, answers, place) {
  case plan, answers {
    NeedInput(request), [] -> Ok(get_request_input(request).question)
    NeedInput(request), [weather] ->
      apply_forecast(backend, state, request, weather, place)
    _, _ -> Error(Unexpected("Expected one forecast."))
  }
}

fn draft(backend, place, item) {
  assistant(backend, "packing", "Write a packing reminder.")
  |> add_guardrail(input_guardrail(name: "private data", check: check_input))
  |> create_state(
    input: "Pack " <> item <> " for " <> place <> ".",
    reference: "packing",
  )
  |> finish(backend, reminder)
}

fn check_input(text) {
  case contains(lowercase(text), "passport=") {
    True -> Trip("Remove the passport field.")
    False -> Pass
  }
}

fn reminder(work: ModelWork) {
  case work.messages {
    [UserMessage([UserText(text)])] -> Ok(workshop.text("Reminder — " <> text))
    _ -> Error(Unexpected("Expected packing details."))
  }
}

fn prepare_reminder(backend, next, place) {
  use plan <- try(
    get_plan(next)
    |> map_error(Rejected("Request rejected.", _)),
  )
  case plan {
    Produced(item) -> draft(backend, place, item)
    _ -> Error(Unexpected("The forecast is missing."))
  }
}

fn apply_forecast(backend, state, request, weather, place) {
  let reply =
    create_reply(request, result: Ok(InputAnswer(json.string(weather))))
  use next <- try(
    apply_reply(state, reply)
    |> map_error(Rejected("Choose rain or sun.", _)),
  )
  prepare_reminder(backend, next, place)
}
