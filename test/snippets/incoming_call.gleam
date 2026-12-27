import dream_agent/a2a.{type Incoming, parse_call}
import dream_agent/error.{type AgentError}
import dream_errors.{type Error}

pub fn incoming(document: String) -> Result(Incoming, Error(AgentError)) {
  parse_call(document)
}
