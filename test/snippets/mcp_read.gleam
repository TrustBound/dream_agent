import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RpcId}
import dream_agent/mcp_content.{
  type ContentRequest, type ContentServer, type Read, start_content,
}
import dream_errors.{type Error}

pub fn read_peer(
  server: ContentServer,
  id: RpcId,
  request: Read,
) -> Result(ContentRequest, Error(AgentError)) {
  start_content(server, id, request)
}
