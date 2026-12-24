import dream_agent/a2a.{
  type Client, type ExchangeMode, type RemoteAgentTool, create_remote_tool,
  remote_agent_tool,
}
import dream_agent/tool.{type Tool}

pub fn remote_service() -> RemoteAgentTool {
  remote_agent_tool(
    name: "research",
    card_url: "https://peer.example/.well-known/agent-card.json",
    description: "Ask the research agent",
  )
}

pub fn bind_remote(
  mode: ExchangeMode,
  client: fn(services) -> Client(stream),
) -> Tool(services) {
  create_remote_tool(remote_service(), mode:, client:)
}
