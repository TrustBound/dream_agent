import dream_access.{type Principal}
import dream_agent/error.{type AgentError}
import dream_agent/goal_history.{
  type Entry, type Query, type Reader, load_goal_history,
}
import dream_errors.{type Error}

pub fn read_goal_history(
  query: Query,
  reader: Reader,
  person: Principal,
) -> Result(List(Entry), Error(AgentError)) {
  load_goal_history(query, using: reader, by: person)
}
