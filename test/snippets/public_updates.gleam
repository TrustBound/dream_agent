import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/event.{
  type AccessCheck, type Entry, type FeedId, type Subscription, type Update,
  start_updates,
}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn public_updates(
  feed: FeedId,
  authorize: fn(Principal, AccessCheck(Update)) ->
    Result(Nil, Error(AgentError)),
  by reader: Principal,
  to subject: Subject(Entry(Update)),
) -> Result(Subscription(Update), Error(AgentError)) {
  start_updates(feed, authorize, by: reader, to: subject)
}
