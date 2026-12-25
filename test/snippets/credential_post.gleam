import dream_agent/error.{type AgentError}
import dream_agent/mcp.{
  type CredentialTransport, type Outbound, run_authorized_post,
}
import dream_errors.{type Error}

pub fn post_with_grant(
  outbound: Outbound,
  transport: CredentialTransport(handle, stream),
) -> Result(Nil, Error(AgentError)) {
  run_authorized_post(outbound, transport)
}
