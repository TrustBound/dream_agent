import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/topic.{
  type MessageEvent, type MessageId, type MessageStore, type Topic, load_message,
  load_messages,
}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn read_event(
  id: MessageId,
  channel: Topic(value),
  store: MessageStore(connection, value),
  reader: Principal,
) -> Result(Option(MessageEvent(value)), Error(AgentError)) {
  load_message(id, store, by: reader, from: channel)
}

pub fn read_events(
  channel: Topic(value),
  store: MessageStore(connection, value),
  reader: Principal,
) -> Result(List(MessageEvent(value)), Error(AgentError)) {
  load_messages(channel, store, by: reader)
}
