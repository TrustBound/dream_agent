import dream_agent/error.{type AgentError}
import dream_agent/mcp_content.{
  type ContentReply, type Origin, type PromptInput, type PromptMessage,
  load_prompt_parts,
}
import dream_agent/message.{type UserPart}
import dream_errors.{type Error}

pub fn review_prompt(
  reply: ContentReply,
  check: fn(Origin, PromptMessage) -> Result(UserPart, Error(AgentError)),
) -> Result(List(PromptInput), Error(AgentError)) {
  load_prompt_parts(reply, release: check)
}
