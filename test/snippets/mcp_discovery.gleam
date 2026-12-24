import dream_agent/error.{type AgentError}
import dream_agent/mcp.{
  type Discovery, type Pending, type Protocol, type Session, load_protocol,
  start_discovery,
}
import dream_errors.{type Error}

pub fn probe_server(session: Session, probe: Discovery) -> Pending {
  start_discovery(session, probe)
}

pub fn read_protocol(session: Session) -> Result(Protocol, Error(AgentError)) {
  load_protocol(session)
}
