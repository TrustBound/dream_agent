import dream_access.{type AudienceAccess}
import dream_agent/error.{type AgentError}
import dream_agent/history.{
  type Entry, type Selection, get_entries, get_messages, load_history,
}
import dream_agent/message.{type Message}
import dream_errors.{type Error}
import gleam/result.{try}

pub fn authorized_input(
  journal: journal,
  read: fn(journal, AudienceAccess) -> Result(Selection, Error(AgentError)),
  audience: AudienceAccess,
) -> Result(#(List(Entry), List(Message)), Error(AgentError)) {
  use view <- try(load_history(journal, read, for: audience))
  Ok(#(get_entries(view), get_messages(view)))
}
