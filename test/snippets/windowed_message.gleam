import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{
  type PublicationWriter, type WindowMode, create_publisher, save_publication,
}
import dream_agent/topic.{type MessageId, type Topic}
import dream_errors.{type Error}
import gleam/result.{try}
import gleam/time/duration.{type Duration}

pub fn submit_event(
  value: value,
  channel: Topic(value),
  writer: PublicationWriter(connection),
  actor: Principal,
  policy: WindowMode,
  window: Duration,
) -> Result(MessageId, Error(AgentError)) {
  use publisher <- try(create_publisher(writer, mode: policy, duration: window))
  save_publication(value, publisher, by: actor, to: channel)
}
