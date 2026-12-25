//// Replay synthetic review references through a fresh VM. The storage
//// fixture performs the authorized database transaction over a private pipe.

import dream_access.{create_agent_ref, get_agent_id}
import dream_agent/config.{Pin}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{InputKey, InputSource}
import dream_agent/identity.{DefinitionVersion, RunId, SessionId}
import dream_agent/workflow.{
  type FeedbackReceipt, type ReviewRound, FeedbackReceipt, ReturnFeedback,
  ReviewRound, StepKey, Writer,
}
import dream_errors.{type Error}
import dream_uuid.{type Uuid, from_string, to_string}
import gleam/int.{parse, to_string as position_to_string}
import gleam/io.{println}
import gleam/option.{Some}
import gleam/string.{join, split}
import snippets/review_delivery.{review_delivery}

pub fn main() -> Nil {
  let assert [
    tenant,
    parent,
    agent,
    version,
    writer,
    session,
    author,
    pin,
    reviewer,
    draft,
    verdict,
  ] = split(exchange("load"), "|")
  let step =
    StepKey(
      tenant,
      RunId(read_id(parent)),
      Pin(create_agent_ref(read_id(agent)), DefinitionVersion(version)),
      "review/round-1",
    )
  let destination =
    Writer(
      tenant,
      RunId(read_id(writer)),
      SessionId(read_id(session)),
      Pin(create_agent_ref(read_id(author)), DefinitionVersion(pin)),
    )
  let key =
    InputKey(
      tenant,
      destination.session,
      InputSource("workflow_review", reviewer),
    )
  let round =
    ReviewRound(
      step,
      destination,
      draft,
      RunId(read_id(reviewer)),
      verdict,
      ReturnFeedback(key),
    )
  let assert Ok(Some(receipt)) = review_delivery(round, commit)
  println("position " <> position_to_string(receipt.accepted_position))
}

fn read_id(value: String) -> Uuid {
  let assert Ok(id) = from_string(value)
  id
}

fn commit(
  round: ReviewRound(String, String),
) -> Result(FeedbackReceipt, Error(AgentError)) {
  let assert ReturnFeedback(key) = round.action
  let RunId(parent) = round.step.run
  let RunId(writer) = round.writer.run
  let SessionId(session) = key.session
  let DefinitionVersion(version) = round.writer.pin.version
  let command =
    join(
      [
        key.organization,
        to_string(parent),
        to_string(writer),
        to_string(session),
        to_string(get_agent_id(round.writer.pin.agent)),
        version,
        round.draft,
        key.source.source,
        key.source.id,
        round.step.key,
        round.verdict,
      ],
      "|",
    )
  let assert [child, receiver, source, accepted] =
    split(exchange("save " <> command), "|")
  let assert Ok(position) = parse(accepted)
  let saved =
    Writer(
      ..round.writer,
      run: RunId(read_id(child)),
      session: SessionId(read_id(receiver)),
    )
  let stored =
    InputKey(
      key.organization,
      saved.session,
      InputSource(key.source.source, source),
    )
  Ok(FeedbackReceipt(round.step, saved, stored, position))
}

@external(erlang, "dream_agent_model_step_fixture", "exchange")
fn exchange(command: String) -> String
