//// Shared request for offline Anthropic checks.

import dream_agent/anthropic.{create_anthropic_model}
import dream_agent/message.{type Message}
import dream_agent/provider.{
  type ModelRequest, MediumEffort, ModelRequest, NoCache, ServerContext,
}
import gleam/option.{None}

pub fn request(messages: List(Message)) -> ModelRequest {
  ModelRequest(
    reference: "private-reference",
    model: create_anthropic_model("sample"),
    instructions: [],
    tools: [],
    messages:,
    output: None,
    effort: MediumEffort,
    max_output_tokens: 50,
    cache: NoCache,
    context: ServerContext(False, False),
    state: None,
    cache_key: "private-scope",
  )
}
