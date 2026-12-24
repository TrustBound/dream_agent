import dream_agent/error.{type AgentError}
import dream_agent/event.{type Entry, type Subscription, route_entry}
import dream_errors.{type Error}

pub fn route_event(
  subscription: Subscription(payload),
  entry: Entry(payload),
) -> Result(Nil, Error(AgentError)) {
  route_entry(subscription, entry)
}
