import dream_access.{type AudienceAccess}
import dream_agent/error.{type AgentError}
import dream_agent/memory.{Search}
import dream_agent/store/postgres.{
  type Availability, type Connection, type Match, create_postgres_store,
  load_matches,
}
import dream_errors.{type Error}

pub fn initialize(
  connection: Connection(services, item),
) -> Result(Availability(services, item), Error(AgentError)) {
  create_postgres_store(connection)
}

pub fn inspect_matches(
  query: String,
  readers: AudienceAccess,
  connection: Connection(services, item),
) -> Result(List(Match(item)), Error(AgentError)) {
  load_matches(Search(query), connection, for: readers)
}
