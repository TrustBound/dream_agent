import dream_agent/decision.{type Decision}
import dream_agent/error.{type AgentError}
import dream_agent/mcp.{type ToolCall, type ToolRevision}
import dream_agent/mcp_input.{
  type Exchange, type InputJournal, type InputKey, type InputPolicy,
  type Response, save_input_answer, start_continuation,
}
import dream_errors.{type Error}

pub fn answer_peer(
  key: InputKey,
  journal: InputJournal,
  policy: InputPolicy,
  input: String,
  reply: Decision(Response),
) -> Result(Nil, Error(AgentError)) {
  save_input_answer(key, journal, policy:, input:, reply:)
}

pub fn continue_tool(
  key: InputKey,
  journal: InputJournal,
  policy: InputPolicy,
  revision: ToolRevision,
  tool: ToolCall(value),
) -> Result(Exchange, Error(AgentError)) {
  start_continuation(key, journal, policy:, revision:, tool:)
}
