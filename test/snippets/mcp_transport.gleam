import dream_agent/error.{type AgentError}
import dream_agent/mcp.{
  type Incoming, type Outbound, type Session, type Transport, handle_packet,
  start_session, stop_session,
}
import dream_errors.{type Error}
import gleam/erlang/process.{type Subject}

pub fn open_transport(
  server: String,
) -> #(Session, Transport, Subject(Outbound)) {
  start_session(server:)
}

pub fn accept_document(
  transport: Transport,
  document: String,
) -> Result(Incoming, Error(AgentError)) {
  handle_packet(transport, document)
}

pub fn close_transport(transport: Transport) -> Nil {
  stop_session(transport)
}
