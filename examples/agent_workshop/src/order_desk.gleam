//// A read-only tool loop. The harness holds the customer's order data.

import dream_access.{Actor, ForPerson, Principal, create_agent_ref}
import dream_agent/action.{ActionRef, ActionRevision, AttemptId}
import dream_agent/agent.{add_tool}
import dream_agent/identity.{RunId}
import dream_agent/message.{
  AssistantMessage, ResultText, Succeeded, ToolResult, ToolResultMessage,
  UserMessage, UserText,
}
import dream_agent/mock_model.{create_tool_reply}
import dream_agent/schema.{string_schema}
import dream_agent/tool.{
  Returned, ToolCall, ToolOutput, run_tool, set_read_only, text_output,
}
import dream_agent/turn.{
  type ModelWork, NeedTools, ToolBatchResult, ToolProposal, apply_reply,
  create_reply, create_state, get_plan, get_request_input,
}
import dream_agent/usage.{Usage}
import dream_uuid.{v4}
import gleam/dict.{from_list, get}
import gleam/json.{string, to_string}
import gleam/option.{None}
import gleam/result.{map_error, try, unwrap}
import workshop.{
  type Problem, Rejected, Unexpected, assistant, finish, get_arguments,
  print_result, run_model, text,
}

/// Run the order desk example with command-line input.
///
/// ```gleam
/// import order_desk
///
/// pub fn example() {
///   order_desk.main()
/// }
/// ```
pub fn main() -> Nil {
  case get_arguments() {
    [order] -> run_lookup(order) |> print_result
    _ -> print_result(Error(Unexpected("Supply an order reference.")))
  }
}

/// Run an order lookup and return its checked status.
///
/// ```gleam
/// import order_desk
///
/// pub fn example() {
///   order_desk.run_lookup("B7")
/// }
/// ```
pub fn run_lookup(order: String) -> Result(String, Problem) {
  let lookup =
    tool.tool(
      name: "order_status",
      description: "Look up one of your orders.",
      input: string_schema(),
      run: find_order,
    )
    |> set_read_only
  let state =
    assistant("orders", "Report the status returned by order_status.")
    |> add_tool(lookup)
    |> create_state(input: order, reference: "tracking")
  use pending <- try(run_model(state, propose))
  use plan <- try(
    get_plan(pending)
    |> map_error(Rejected("Request rejected.", _)),
  )
  use request <- try(case plan {
    NeedTools(request) -> Ok(request)
    _ -> Error(Unexpected("Expected an order lookup."))
  })
  let batch = get_request_input(request)
  use proposal <- try(get_proposal(batch.proposals))
  // Scope the available rows to the signed-in customer before dispatch.
  let orders = from_list([#("B7", "In transit"), #("R2", "Delivered")])
  let actor =
    Actor(ForPerson(Principal("lee", "shop", [])), [create_agent_ref(v4())])
  let call =
    ToolCall(
      RunId(v4()),
      proposal.call_id,
      ActionRef(v4()),
      ActionRevision(v4()),
      AttemptId(v4()),
      actor,
      None,
      "orders",
    )
  use output <- try(
    run_tool(lookup, call, orders, arguments: to_string(proposal.arguments))
    |> map_error(Rejected("Invalid order reference.", _)),
  )
  use parts <- try(get_parts(output))
  let observation =
    ToolResult(proposal.call_id, proposal.name, parts, Succeeded)
  let reply = create_reply(request, result: Ok(ToolBatchResult([observation])))
  use next <- try(
    apply_reply(pending, reply)
    |> map_error(Rejected("Unmatched observation.", _)),
  )
  finish(next, summarize)
}

fn find_order(order, _call, orders) {
  let status = get(orders, order) |> unwrap("No matching order")
  Ok(text_output(status))
}

fn propose(work: ModelWork) {
  case work.messages {
    [UserMessage([UserText(order)])] ->
      Ok(create_tool_reply(
        name: "order_status",
        arguments: string(order),
        call_id: "lookup",
        message_id: "proposal",
        usage: Usage(0, 0, 0, 0, 1, 1),
      ))
    _ -> Error(Unexpected("Expected an order."))
  }
}

fn summarize(work: ModelWork) {
  case work.messages {
    [
      UserMessage(_),
      AssistantMessage(_),
      ToolResultMessage([
        ToolResult(_, "order_status", [ResultText(status)], Succeeded),
      ]),
    ] -> Ok(text(status <> "."))
    _ -> Error(Unexpected("No confirmed status."))
  }
}

fn get_proposal(proposals) {
  case proposals {
    [ToolProposal(_, "order_status", _) as proposal] -> Ok(proposal)
    _ -> Error(Unexpected("Unexpected tool request."))
  }
}

fn get_parts(output) {
  case output {
    Returned(ToolOutput(parts)) -> Ok(parts)
    _ -> Error(Unexpected("The lookup did not return a status."))
  }
}
