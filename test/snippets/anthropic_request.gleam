import dream_agent/anthropic.{create_anthropic_model, serialize_request}
import dream_agent/failure.{type ProviderFailure}
import dream_agent/message.{UserMessage, UserText}
import dream_agent/provider.{
  type Effort, ModelRequest, NoCache, ServerContext, StableInstructions,
}
import gleam/option.{None}

pub fn anthropic_request(
  model_id: String,
  effort: Effort,
  tokens: Int,
) -> Result(String, ProviderFailure) {
  ModelRequest(
    reference: "first",
    model: create_anthropic_model(model_id),
    instructions: [StableInstructions("Translate into Italian.")],
    tools: [],
    messages: [UserMessage([UserText("Good morning")])],
    output: None,
    effort:,
    max_output_tokens: tokens,
    cache: NoCache,
    context: ServerContext(False, False),
    state: None,
    cache_key: "example",
  )
  |> serialize_request
}
