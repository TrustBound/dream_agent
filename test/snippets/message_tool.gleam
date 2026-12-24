import dream_agent/subagent.{type MessageStore, create_agent_message_tool}
import dream_agent/tool.{type Tool}
import gleam/function.{identity}

pub fn message_tool() -> Tool(MessageStore(transaction)) {
  create_agent_message_tool(identity)
}
