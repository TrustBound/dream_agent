import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/event.{
  type ContentRef, type ContentStore, type Entry, load_content,
}
import dream_agent/replay.{type Content}
import dream_errors.{type Error}
import gleam/option.{type Option}

pub fn read_content(
  entry: Entry(ContentRef),
  store: ContentStore(connection, value),
  reader: Principal,
) -> Result(Option(Entry(Content(value))), Error(AgentError)) {
  load_content(entry, store, by: reader)
}
