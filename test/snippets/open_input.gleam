import dream_agent/error.{type AgentError}
import dream_agent/mcp.{type ToolCall, type ToolRevision}
import dream_agent/mcp_input.{
  type Exchange, type InputBinding, type InputJournal, type InputKey,
  type InputPolicy, type InputRequest, save_input_requests, start_input_call,
}
import dream_errors.{type Error}

pub fn ask_peer(
  revision: ToolRevision,
  tool: ToolCall(value),
  binding: InputBinding,
) -> Result(Exchange, Error(AgentError)) {
  start_input_call(revision, tool, binding:)
}

pub fn open_questions(
  request: InputRequest,
  journal: InputJournal,
  policy: InputPolicy,
) -> Result(InputKey, Error(AgentError)) {
  save_input_requests(request, journal, policy:)
}
