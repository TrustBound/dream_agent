//// Route an incoming ticket to a specialist using checked model output.

import dream_agent/agent.{output}
import dream_agent/message.{UserMessage, UserText}
import dream_agent/schema.{enum_schema}
import dream_agent/turn.{type ModelWork, create_state}
import gleam/json.{to_string}
import gleam/result.{try}
import gleam/string.{contains, lowercase}
import workshop.{
  type Problem, Unexpected, assistant, finish, get_arguments, print_result,
}

/// Select the next agent from a closed set.
pub type Queue {
  /// Help with receipts.
  Accounts
  /// Ask for an order number.
  Delivery
  /// Clarify an ambiguous ticket.
  General
}

/// Run the inbox example with command-line input.
///
/// ```gleam
/// import inbox
///
/// pub fn example() {
///   inbox.main()
/// }
/// ```
pub fn main() -> Nil {
  case get_arguments() {
    [ticket] -> run_ticket(ticket) |> print_result
    _ -> print_result(Error(Unexpected("Supply a quoted support request.")))
  }
}

/// Select a specialist and read its answer.
///
/// ```gleam
/// import inbox
///
/// pub fn example() {
///   inbox.run_ticket("Parcel")
/// }
/// ```
pub fn run_ticket(ticket: String) -> Result(String, Problem) {
  use queue <- try(classify(ticket, local_classifier))
  let #(name, instruction, reply) = get_specialist(queue)
  let specialist = assistant(name, instruction)
  use answer <- try(
    create_state(specialist, input: ticket, reference: "specialist")
    |> finish(fn(_) { Ok(workshop.text(reply)) }),
  )
  Ok(name <> " — " <> answer)
}

/// Check a classifier reply before routing the original ticket.
///
/// ```gleam
/// import inbox
///
/// pub fn example(respond) {
///   inbox.classify("Parcel", respond)
/// }
/// ```
pub fn classify(ticket, respond) -> Result(Queue, Problem) {
  let queues =
    enum_schema(#("accounts", Accounts), [
      #("delivery", Delivery),
      #("general", General),
    ])
  assistant("triage", "Choose the team that can answer this ticket.")
  |> output(queues)
  |> create_state(input: ticket, reference: "triage")
  |> finish(respond)
}

fn local_classifier(work: ModelWork) {
  case work.messages {
    [UserMessage([UserText(ticket)])] -> {
      let text = lowercase(ticket)
      let queue = get_queue(text)
      Ok(workshop.text(to_string(json.string(queue))))
    }
    _ -> Error(Unexpected("Expected a ticket."))
  }
}

fn get_specialist(queue) {
  case queue {
    Accounts -> #(
      "accounts",
      "Explain how to get a receipt.",
      "Open Billing and select Download receipt.",
    )
    Delivery -> #(
      "delivery",
      "Ask for the order reference.",
      "Which order should I track?",
    )
    General -> #(
      "front desk",
      "Ask for clarification.",
      "What can I help you with?",
    )
  }
}

fn get_queue(text) {
  case contains(text, "receipt"), contains(text, "parcel") {
    True, False -> "accounts"
    False, True -> "delivery"
    _, _ -> "general"
  }
}
