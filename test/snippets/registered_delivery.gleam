import dream_agent/agent.{type AgentBinding, add_subscription}
import dream_agent/config.{
  type Pin, type Registry, type StoredInput, find_subscribers,
  serialize_delivery,
}
import dream_agent/error.{type AgentError}
import dream_agent/topic.{type Publication, type Topic, NamedSource}
import dream_errors.{type Error}

pub fn listen(
  binding: AgentBinding(services, input, output),
  channel: Topic(input),
) -> AgentBinding(services, input, output) {
  add_subscription(binding, to: channel)
}

pub fn recipients(
  message: Publication,
  registry: Registry(services),
) -> List(Pin) {
  find_subscribers(NamedSource(message.name, message.version), registry)
}

pub fn prepare_delivery(
  message: Publication,
  pin: Pin,
  registry: Registry(services),
) -> Result(StoredInput, Error(AgentError)) {
  serialize_delivery(message, to: pin, using: registry)
}
