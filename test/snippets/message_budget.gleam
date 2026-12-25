import dream_agent/config.{create_message_count}
import dream_agent/error.{type AgentError}
import dream_agent/limit.{
  type Budget, CountDeliveries, CountPublications, MessageCap, add_cap,
  create_budget, get_message_count,
}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn message_budget(
  publications: Int,
  deliveries: Int,
) -> Result(Budget, Error(AgentError)) {
  use messages <- try(create_message_count(publications))
  use recipients <- try(create_message_count(deliveries))
  create_budget(MessageCap(CountPublications(messages)))
  |> add_cap(MessageCap(CountDeliveries(recipients)))
  |> Ok
}

pub fn checked_count(count: Int) -> Result(Int, Error(AgentError)) {
  use slots <- try(create_message_count(count))
  Ok(get_message_count(slots))
}
