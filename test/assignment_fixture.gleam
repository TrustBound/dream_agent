//// Connect the reviewed decision and writer to a synthetic SQL transaction.

import dream_access.{type Principal, Principal}
import dream_agent/action.{ActionRef, ActionRevision}
import dream_agent/decision.{
  type AssignmentReceipt, type Reassignment, AssignmentReceipt, AssignmentWriter,
  Decision, DecisionVersion, Person, Reassignment, ReviewedAction,
}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{DecisionId}
import dream_errors.{type Error}
import dream_uuid.{type Uuid, from_string, to_string}
import gleam/io.{println}
import gleam/option.{Some}
import gleam/string.{join, split}
import snippets/reassignment.{transfer}

pub fn main() -> Nil {
  let assert [tenant, id, version, reference, revision, previous] =
    split(exchange("view"), "|")
  let proposal =
    ReviewedAction(ActionRef(uuid(reference)), ActionRevision(uuid(revision)))
  let view =
    Decision(
      DecisionId(uuid(id)),
      DecisionVersion(uuid(version)),
      tenant,
      Some(Person(previous)),
      Some(proposal),
      "private proposal",
    )
  let actor = Principal("manager", tenant, [])
  let assert Ok(DecisionVersion(changed)) =
    transfer(
      view,
      AssignmentWriter(Nil, save),
      actor,
      Person("sam"),
      "on leave",
    )
  println("committed " <> to_string(changed))
}

fn save(
  _: Nil,
  actor: Principal,
  request: Reassignment,
  reason: String,
) -> Result(AssignmentReceipt, Error(AgentError)) {
  let Reassignment(
    tenant,
    DecisionId(id),
    DecisionVersion(reviewed),
    action,
    previous,
    caller,
    recipient,
  ) = request
  let assert Some(ReviewedAction(ActionRef(reference), ActionRevision(revision))) =
    action
  let assert Some(original) = previous
  let assert True = #(actor.organization, actor.id) == #(tenant, caller)
  let line =
    exchange(join(
      [
        tenant,
        to_string(id),
        to_string(reviewed),
        to_string(reference),
        to_string(revision),
        original.id,
        caller,
        recipient.id,
        reason,
      ],
      "|",
    ))
  let assert [
    scope,
    target,
    old,
    intent,
    details,
    prior,
    manager,
    person,
    current,
  ] = split(line, "|")
  let saved =
    Reassignment(
      scope,
      DecisionId(uuid(target)),
      DecisionVersion(uuid(old)),
      Some(ReviewedAction(
        ActionRef(uuid(intent)),
        ActionRevision(uuid(details)),
      )),
      Some(Person(prior)),
      manager,
      Person(person),
    )
  Ok(AssignmentReceipt(saved, DecisionVersion(uuid(current))))
}

fn uuid(text: String) -> Uuid {
  let assert Ok(value) = from_string(text)
  value
}

@external(erlang, "dream_agent_model_step_fixture", "exchange")
fn exchange(command: String) -> String
