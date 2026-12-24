import dream_agent/identity.{type RpcId}
import dream_agent/mcp.{type Pending, type Session, Call, start_request}
import gleam/option.{None}

pub fn start_ping(session: Session, id: RpcId) -> Pending {
  start_request(session, Call(id, "ping", None))
}
