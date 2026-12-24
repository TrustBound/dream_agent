import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/event.{
  type AccessCheck, type Diagnostic, type Entry, type FeedId, type Subscription,
  start_diagnostics,
}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn developer_diagnostics(
  feed: FeedId,
  authorize: fn(Principal, AccessCheck(Diagnostic)) ->
    Result(Nil, Error(AgentError)),
  by reader: Principal,
  to subject: Subject(Entry(Diagnostic)),
) -> Result(Subscription(Diagnostic), Error(AgentError)) {
  start_diagnostics(feed, authorize, by: reader, to: subject)
}
