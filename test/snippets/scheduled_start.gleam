import dream_agent/authorization.{type ManagedResult}
import dream_agent/config.{type Pin, type Registry, type StoredInput}
import dream_agent/error.{type AgentError}
import dream_agent/execution.{type SponsorWriter, start_scheduled_agent}
import dream_agent/schedule.{type Tick}
import dream_agent/topic.{type Publication}
import dream_errors.{type Error}

pub fn start_subscriber(
  tick: Tick,
  message: Publication,
  pin: Pin,
  registry: Registry(services),
  transaction: store,
  writer: SponsorWriter(store, services, StoredInput, value),
) -> Result(ManagedResult(value), Error(AgentError)) {
  start_scheduled_agent(
    tick,
    message,
    to: pin,
    using: registry,
    transaction: transaction,
    writer: writer,
  )
}
