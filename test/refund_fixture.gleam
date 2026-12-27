//// The model's refund action survives the loss of its provider receipt.
//// Only the status handler can access the independent payment ledger.

import dream_access.{Actor, ForPerson, Principal}
import dream_agent/action.{
  type LookupContext, ActionRef, ActionRevision, Inconclusive, LookupContext,
  Observed, Unsupported,
}
import dream_agent/goal.{EvidenceRef}
import dream_agent/schema.{integer_schema}
import dream_agent/tool.{Returned, run_lookup, set_action_status, tool}
import dream_agent/tool_test.{unexpected_write}
import dream_uuid.{from_string, to_string}
import gleam/dict.{new}
import gleam/io.{println}
import gleam/string.{split}

pub fn main() -> Nil {
  let assert [key, revision, mode] = split(exchange("action"), "|")
  let assert Ok(action) = from_string(key)
  let assert Ok(version) = from_string(revision)
  let actor = Actor(ForPerson(Principal("lee", "red", ["support_lead"])), [])
  let context = LookupContext(actor, ActionRevision(version), "read")
  let refund =
    tool(
      name: "refund",
      description: "Refund order",
      input: integer_schema(),
      run: unexpected_write,
    )
  let operation = case mode {
    "unsupported" -> refund
    _ -> set_action_status(refund, read: read_status)
  }
  report(run_lookup(operation, ActionRef(action), context, new()))
}

fn report(result) {
  case result {
    Returned(Observed([EvidenceRef(receipt)])) ->
      println("confirmed " <> to_string(receipt))
    Returned(Inconclusive([])) -> println("inconclusive")
    Returned(Unsupported) -> println("unsupported")
    _ -> panic as "Unexpected lookup outcome"
  }
}

fn read_status(action, context: LookupContext, _) {
  let ActionRef(key) = action
  let ActionRevision(version) = context.revision
  case exchange("lookup " <> to_string(key) <> "|" <> to_string(version)) {
    "missing" -> Ok(Inconclusive([]))
    raw -> {
      let assert Ok(receipt) = from_string(raw)
      Ok(Observed([EvidenceRef(receipt)]))
    }
  }
}

@external(erlang, "dream_agent_model_step_fixture", "exchange")
fn exchange(command: String) -> String
