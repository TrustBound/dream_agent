import dream_agent/a2a.{
  type Client, type Observation, type Operation, run_exchange,
}
import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RpcId}
import dream_agent/tool.{type ToolCall}
import dream_errors.{type Error}
import snippets/remote_service.{remote_service}

pub fn remote_exchange(
  operation: Operation,
  call: ToolCall,
  id: RpcId,
  client: Client(stream),
) -> Result(Observation, Error(AgentError)) {
  run_exchange(operation, client, remote: remote_service(), call:, id:)
}
