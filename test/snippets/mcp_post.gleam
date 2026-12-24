import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RpcId}
import dream_agent/mcp.{
  type HttpTransport, type Outbound, outbound_to_wire, run_post,
}
import dream_errors.{type Error}

pub fn send_request(
  outbound: Outbound,
  transport: HttpTransport(stream),
) -> Result(Nil, Error(AgentError)) {
  run_post(outbound, transport)
}

pub fn read_document(outbound: Outbound) -> #(RpcId, String) {
  outbound_to_wire(outbound)
}
