//// Script model replies around real journal and destination observations.
//// The harness supplies the outcomes. Tool call IDs never identify payments.

import dream_access.{
  Action, Actor, Allow, ForPerson, Principal, allow, anyone, authorize_action,
  create_agent_ref, permission, rules, through,
}
import dream_agent/action.{ActionRef, ActionRevision, AttemptId}
import dream_agent/agent.{add_guardrail, add_tool, agent, model}
import dream_agent/guardrail.{Pass, Trip, output_guardrail}
import dream_agent/identity.{RunId}
import dream_agent/message.{Failed, ResultText, Succeeded, ToolResult}
import dream_agent/mock_model.{create_text_reply, create_tool_reply}
import dream_agent/schema.{integer_schema}
import dream_agent/tool.{
  Returned, ToolCall, ToolOutput, run_tool, set_read_only, text_output, tool,
}
import dream_agent/turn.{
  NeedModel, NeedTools, Produced, ToolBatch, ToolBatchResult, ToolProposal,
  apply_reply, create_reply, create_state, get_plan, get_request_input,
}
import dream_agent/usage.{Usage}
import dream_uuid.{max, namespace_oid, namespace_url, nil}
import gleam/io.{println}
import gleam/json.{int, to_string}
import gleam/option.{None}
import snippets/scripted_model.{scripted_model}

type Operation {
  Lookup
}

pub fn main() -> Nil {
  let lookup =
    tool(
      name: "lookup",
      description: "Read order",
      input: integer_schema(),
      run: read_order,
    )
    |> set_read_only
  let definition =
    agent(name: "support")
    |> model(scripted_model())
    |> add_tool(lookup)
    |> add_tool(tool(
      name: "refund",
      description: "Refund order",
      input: integer_schema(),
      run: unexpected,
    ))
    |> add_tool(tool(
      name: "email",
      description: "Confirm refund",
      input: integer_schema(),
      run: unexpected,
    ))
    |> add_guardrail(output_guardrail(name: "both outcomes", check: check_reply))
  let input = exchange("input")
  let state = create_state(definition, input:, reference: "refund")
  let #(pending, batch, arguments) = propose(state, "lookup")
  let result = authorize_lookup(lookup, arguments)
  let found = advance(pending, batch, result)
  let paid = perform(found, "refund", "confirmed", Succeeded)
  let notified = perform(paid, "email", "failed", Failed)
  let assert Ok(NeedModel(request)) = get_plan(notified)
  let response =
    create_text_reply(
      "Refund confirmed. Confirmation email failed.",
      message_id: "final",
      usage: Usage(1, 2, 0, 0, 1, 0),
    )
  let assert Ok(done) =
    apply_reply(notified, create_reply(request, result: Ok(response)))
  let assert Ok(Produced(text)) = get_plan(done)
  println(text)
}

fn check_reply(text) {
  case text {
    "Refund confirmed. Confirmation email failed." -> Pass
    _ -> Trip("Missing refund or confirmation result")
  }
}

fn propose(state, name) {
  let assert Ok(NeedModel(request)) = get_plan(state)
  let reply =
    create_tool_reply(
      name:,
      arguments: int(1182),
      call_id: name,
      message_id: "ask-" <> name,
      usage: Usage(1, 2, 0, 0, 1, 0),
    )
  let assert Ok(pending) =
    apply_reply(state, create_reply(request, result: Ok(reply)))
  let assert Ok(NeedTools(batch)) = get_plan(pending)
  let assert ToolBatch([ToolProposal(id, operation, arguments)], _) =
    get_request_input(batch)
  let assert True =
    #(id, operation, to_string(arguments)) == #(name, name, "1182")
  #(pending, batch, arguments)
}

fn authorize_lookup(lookup, arguments) {
  let key = create_agent_ref(namespace_oid)
  let policy =
    rules()
    |> allow(anyone(), to: permission(Lookup))
    |> allow(through(anyone(), key), to: permission(Lookup))
  let actor = Actor(ForPerson(Principal("lee", "red", [])), [key])
  let assert Allow =
    authorize_action(policy, actor, Action(Lookup, "red", None))
  let call =
    ToolCall(
      RunId(nil),
      "lookup",
      ActionRef(namespace_url),
      ActionRevision(max),
      AttemptId(nil),
      actor,
      None,
      "support",
    )
  let assert Ok(Returned(ToolOutput(parts))) =
    run_tool(lookup, call, Nil, arguments: to_string(arguments))
  ToolResult("lookup", "lookup", parts, Succeeded)
}

fn read_order(id, _, _) {
  let assert 1182 = id
  Ok(text_output("1182 found"))
}

fn unexpected(_, _, _) {
  panic as "Only the approved journal dispatch may write"
}

fn perform(state, name, expected, status) {
  let #(pending, batch, _) = propose(state, name)
  let observed = exchange(name <> " 1182")
  let assert True = observed == expected
  advance(
    pending,
    batch,
    ToolResult(name, name, [ResultText(observed)], status),
  )
}

fn advance(pending, batch, result) {
  let assert Ok(next) =
    apply_reply(
      pending,
      create_reply(batch, result: Ok(ToolBatchResult([result]))),
    )
  next
}

@external(erlang, "dream_agent_model_step_fixture", "exchange")
fn exchange(command: String) -> String
