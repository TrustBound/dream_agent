//// Local harness for examples. The model sees only the planned request.

import dream_agent/agent.{type Agent, model}
import dream_agent/error.{type AgentError}
import dream_agent/mock_model.{create_mock_model, create_text_reply}
import dream_agent/provider.{type ModelResponse, ModelOptions}
import dream_agent/turn.{
  type ModelWork, type State, NeedModel, Produced, apply_reply, create_reply,
  get_plan, get_request_input,
}
import dream_agent/usage.{Usage}
import dream_errors.{type Error}
import gleam/erlang/charlist.{type Charlist, to_string}
import gleam/io.{println, println_error}
import gleam/list.{map}
import gleam/result.{map_error, try}

/// Keep the underlying failure available to a trusted caller.
pub type Problem {
  /// A request failed an Agent check.
  Rejected(message: String, cause: Error(AgentError))
  /// The local script could not interpret the requested step.
  Unexpected(message: String)
}

/// Return the text safe to display at the command line.
///
/// ```gleam
/// import workshop
///
/// pub fn example() {
///   workshop.get_message(workshop.Unexpected("Missing input"))
/// }
/// ```
pub fn get_message(problem: Problem) -> String {
  case problem {
    Rejected(message, _) | Unexpected(message) -> message
  }
}

/// Read the words after the command separator.
///
/// ```gleam
/// import workshop
///
/// pub fn example() {
///   workshop.get_arguments()
/// }
/// ```
pub fn get_arguments() -> List(String) {
  map(arguments(), to_string)
}

/// Print an answer or a safe description of the failure.
///
/// ```gleam
/// import workshop
///
/// pub fn example() {
///   workshop.print_result(Ok("Delivered."))
/// }
/// ```
pub fn print_result(value: Result(String, Problem)) -> Nil {
  case value {
    Ok(text) -> println(text)
    Error(reason) -> println_error("Stopped. " <> get_message(reason))
  }
}

/// Build a text agent for the fixture model.
///
/// ```gleam
/// import workshop
///
/// pub fn example() {
///   workshop.assistant("orders", "Track an order.")
/// }
/// ```
pub fn assistant(
  name: String,
  instructions: String,
) -> Agent(services, String, String) {
  agent.agent(name:)
  |> model(create_mock_model(id: "local", options: ModelOptions([])))
  |> agent.instructions(instructions)
}

// Fixture usage describes an offline response. No tokens were billed.
/// Wrap a local answer in a model response.
///
/// ```gleam
/// import workshop
///
/// pub fn example() {
///   workshop.text("Delivered.")
/// }
/// ```
pub fn text(value: String) -> ModelResponse {
  create_text_reply(value, message_id: "answer", usage: Usage(0, 0, 0, 0, 1, 0))
}

/// Apply one model reply and leave the next step to the caller.
///
/// ```gleam
/// import workshop
///
/// pub fn example(state) {
///   workshop.run_model(state, fn(_) { Ok(workshop.text("Ready")) })
/// }
/// ```
pub fn run_model(
  state: State(services, output),
  respond: fn(ModelWork) -> Result(ModelResponse, Problem),
) -> Result(State(services, output), Problem) {
  use plan <- try(
    get_plan(state) |> map_error(Rejected("Request rejected.", _)),
  )
  case plan {
    NeedModel(request) -> {
      use response <- try(respond(get_request_input(request)))
      apply_reply(state, create_reply(request, result: Ok(response)))
      |> map_error(Rejected("Reply rejected.", _))
    }
    _ -> Error(Unexpected("Expected a model request."))
  }
}

/// Run a final model step and read the checked value.
///
/// ```gleam
/// import workshop
///
/// pub fn example(state) {
///   workshop.finish(state, fn(_) { Ok(workshop.text("Ready")) })
/// }
/// ```
pub fn finish(
  state: State(services, output),
  respond: fn(ModelWork) -> Result(ModelResponse, Problem),
) -> Result(output, Problem) {
  use next <- try(run_model(state, respond))
  use plan <- try(get_plan(next) |> map_error(Rejected("Request rejected.", _)))
  case plan {
    Produced(value) -> Ok(value)
    _ -> Error(Unexpected("Expected a completed turn."))
  }
}

@external(erlang, "init", "get_plain_arguments")
fn arguments() -> List(Charlist)
