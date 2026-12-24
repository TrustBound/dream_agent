import dream_agent/error.{type AgentError}
import dream_agent/identity.{type RpcId}
import dream_agent/mcp.{
  type Pending, type Session, type ToolCall, type ToolRevision,
  load_tool_revision, start_tool_call, start_tool_list,
}
import dream_errors.{type Error}
import gleam/dict.{type Dict}
import gleam/json.{type Json}

pub fn discover_tools(
  revision: ToolRevision,
  id: RpcId,
  parameters: Dict(String, Json),
) -> Pending {
  start_tool_list(revision, id, parameters)
}

pub fn invoke_tool(
  revision: ToolRevision,
  tool: ToolCall(value),
) -> Result(Pending, Error(AgentError)) {
  start_tool_call(revision, tool)
}

pub fn read_revision(
  session: Session,
) -> Result(ToolRevision, Error(AgentError)) {
  load_tool_revision(session)
}
