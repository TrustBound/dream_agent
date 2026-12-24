import dream_agent/error.{type AgentError}
import dream_agent/topic.{
  type Message, type MessageId, type Topic, Completion, Named, build_message,
  deserialize_publication, get_source, serialize_publication,
}
import dream_errors.{type Error}
import gleam/option.{type Option, None, Some}

pub fn deliver_alert(
  channel: Topic(value),
  body: value,
  id: MessageId,
) -> Option(Result(Message(value), Error(AgentError))) {
  case get_source(channel) {
    Named(codec) -> {
      let message = build_message(channel, body, id:)
      let stored = serialize_publication(message, using: codec)
      Some(deserialize_publication(stored, using: codec))
    }
    Completion(_) -> None
  }
}
